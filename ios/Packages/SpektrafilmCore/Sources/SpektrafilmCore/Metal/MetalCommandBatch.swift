import Accelerate
import Foundation
import Metal
import simd

// MARK: - Command Batching & Reusable Scratch Texture Pool

internal final class CommandBatch {
    var onStage: ((CommandBatch, FilmSimulationStage) throws -> Void)?

    /// Set for background work: each GPU pass is finished on its own, and this is called before the next one.
    var betweenPasses: (() throws -> Void)?

    func begin(_ stage: FilmSimulationStage) throws {
        try onStage?(self, stage)
    }

    private let commandQueue: MTLCommandQueue
    private var currentBuffer: MTLCommandBuffer?
    private var activeComputeEncoder: MTLComputeCommandEncoder?
    private var retained: [AnyObject] = []

    init(commandQueue: MTLCommandQueue) {
        self.commandQueue = commandQueue
    }

    private func buffer() throws -> MTLCommandBuffer {
        if let existing = currentBuffer {
            return existing
        }
        guard let created = commandQueue.makeCommandBuffer() else {
            throw MetalEngineError.commandBufferFailed("makeCommandBuffer returned nil")
        }
        currentBuffer = created
        return created
    }

    private func endComputeEncoderIfActive() {
        if let enc = activeComputeEncoder {
            enc.endEncoding()
            activeComputeEncoder = nil
        }
    }

    func retain(_ resource: AnyObject) {
        retained.append(resource)
    }

    func encodeCompute(_ body: (MTLComputeCommandEncoder) -> Void) throws {
        let enc: MTLComputeCommandEncoder
        if let existing = activeComputeEncoder {
            enc = existing
        } else {
            let cmd = try buffer()
            guard let created = cmd.makeComputeCommandEncoder() else {
                throw MetalEngineError.commandBufferFailed("makeComputeCommandEncoder returned nil")
            }
            activeComputeEncoder = created
            enc = created
        }
        body(enc)
        if let betweenPasses {
            try flush()
            try betweenPasses()
        }
    }

    func encodeBlit(_ body: (MTLBlitCommandEncoder) -> Void) throws {
        endComputeEncoderIfActive()
        let cmd = try buffer()
        guard let blit = cmd.makeBlitCommandEncoder() else {
            throw MetalEngineError.commandBufferFailed("makeBlitCommandEncoder returned nil")
        }
        body(blit)
        blit.endEncoding()
    }

    func flush() throws {
        endComputeEncoderIfActive()
        guard let cmd = currentBuffer else {
            retained.removeAll(keepingCapacity: false)
            return
        }
        currentBuffer = nil
        cmd.commit()
        cmd.waitUntilCompleted()
        retained.removeAll(keepingCapacity: false)
        if let err = cmd.error {
            throw MetalEngineError.fromCommandBufferError(err)
        }
    }

    func cancelIfUncommitted() {
        endComputeEncoderIfActive()
        currentBuffer = nil
        retained.removeAll(keepingCapacity: false)
    }
}

internal final class TexturePool {
    private struct Key: Hashable {
        let width: Int
        let height: Int
        let format: MTLPixelFormat
    }

    private let device: MTLDevice
    private var available: [Key: [MTLTexture]] = [:]
    private var allAllocated: [MTLTexture] = []

    init(device: MTLDevice) {
        self.device = device
    }

    func checkout(width: Int, height: Int, format: MTLPixelFormat) throws -> MTLTexture {
        let key = Key(width: width, height: height, format: format)
        if var list = available[key], let tex = list.popLast() {
            available[key] = list
            return tex
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalEngineError.textureAllocationFailed(width, height)
        }
        allAllocated.append(tex)
        return tex
    }

    func checkin(_ tex: MTLTexture) {
        let key = Key(width: tex.width, height: tex.height, format: tex.pixelFormat)
        available[key, default: []].append(tex)
    }

    func releaseAll() {
        available.removeAll(keepingCapacity: false)
        allAllocated.removeAll(keepingCapacity: false)
    }
}

// MARK: - Async Serial Gate for GPU VRAM Safety

internal actor AsyncSerialGate {
    private var isLocked: Bool = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    func acquire() async throws {
        try Task.checkCancellation()
        if !isLocked {
            isLocked = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                if !isLocked {
                    isLocked = true
                    cont.resume()
                    return
                }
                waiters.append((id: id, continuation: cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let entry = waiters.remove(at: idx)
            entry.continuation.resume(throwing: CancellationError())
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        isLocked = false
    }
}

