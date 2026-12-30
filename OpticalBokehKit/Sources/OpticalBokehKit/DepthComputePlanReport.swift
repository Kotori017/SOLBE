import CoreML
import Foundation

/// Where the depth model's time goes, from Core ML's own compute plan (`MLComputePlan`): every ML Program
/// operation's estimated relative cost and the device Core ML prefers for it, aggregated by operator type.
///
/// Used by the on-device benchmark because Xcode's Performance Report runs out of memory on the H+ 2048
/// model on iPhone. The cost is Core ML's estimate (a relative weight, not a measurement), so read it as
/// "share of the model", not milliseconds.
public enum DepthComputePlanReport {
    public struct OperatorRow: Sendable {
        /// MIL operator name without the opset prefix (e.g. `linear`, `scaled_dot_product_attention`).
        public let op: String
        public let count: Int
        /// Share of the summed estimated cost of all operations (0...1).
        public let costShare: Double
        /// Operation count per preferred device ("GPU", "CPU", "ANE").
        public let devices: [String: Int]
    }

    public struct Report: Sendable {
        public let functionName: String?
        public let operationCount: Int
        public let rows: [OperatorRow]
        /// Share of estimated cost on operations whose preferred device is the CPU.
        public let cpuCostShare: Double
        /// Operations Core ML places on the CPU: "<op> -> <first output name> (<cost share>)".
        public let cpuOperations: [String]
        public let loadSeconds: Double
    }

    /// Picks the function of a multi-function model whose `res_<W>x<H>` slot matches `aspect` (W/H) at
    /// the given long side; `nil` for single-function models.
    public static func functionName(in compiledModelURL: URL, longSide: Int, aspect: Double) async -> String? {
        let asset = try? MLModelAsset(url: compiledModelURL)
        guard let names = try? await asset?.functionNames, !names.isEmpty else { return nil }
        let slots: [(String, Int, Int)] = names.compactMap { name in
            let parts = name.replacingOccurrences(of: "res_", with: "").split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
            return (name, w, h)
        }
        let atTier = slots.filter { max($0.1, $0.2) == longSide }
        let pool = atTier.isEmpty ? slots : atTier
        return pool.min { a, b in
            abs(log(Double(a.1) / Double(a.2) / aspect)) < abs(log(Double(b.1) / Double(b.2) / aspect))
        }?.0 ?? names.first
    }

    public static func analyze(compiledModelURL: URL, functionName: String?,
                               computeUnits: MLComputeUnits = .cpuAndGPU) async throws -> Report {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = computeUnits
        if let functionName { cfg.functionName = functionName }
        let t0 = CFAbsoluteTimeGetCurrent()
        let plan = try await MLComputePlan.load(contentsOf: compiledModelURL, configuration: cfg)
        let loadSeconds = CFAbsoluteTimeGetCurrent() - t0
        guard case .program(let program) = plan.modelStructure else {
            throw NSError(domain: "DepthComputePlanReport", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "not an ML Program"])
        }
        let function = functionName.flatMap { program.functions[$0] } ?? program.functions["main"]
            ?? program.functions.values.first
        guard let function else {
            throw NSError(domain: "DepthComputePlanReport", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "no function in compute plan"])
        }

        var cost: [String: Double] = [:]
        var count: [String: Int] = [:]
        var devices: [String: [String: Int]] = [:]
        var total = 0.0, cpuCost = 0.0
        var opCount = 0
        var cpuOps: [(String, Double)] = []
        func visit(_ block: MLModelStructure.Program.Block) {
            for op in block.operations {
                for inner in op.blocks { visit(inner) }
                let name = op.operatorName.split(separator: ".").last.map(String.init) ?? op.operatorName
                if name == "const" { continue }
                opCount += 1
                let w = plan.estimatedCost(of: op)?.weight ?? 0
                cost[name, default: 0] += w
                count[name, default: 0] += 1
                total += w
                let dev: String
                switch plan.deviceUsage(for: op)?.preferred {
                case .gpu?: dev = "GPU"
                case .cpu?:
                    dev = "CPU"
                    cpuCost += w
                    cpuOps.append(("\(name) -> \(op.outputs.first?.name ?? "?")", w))
                case .neuralEngine?: dev = "ANE"
                default: dev = "-"
                }
                devices[name, default: [:]][dev, default: 0] += 1
            }
        }
        visit(function.block)
        let rows = cost.keys.map { k in
            OperatorRow(op: k, count: count[k] ?? 0, costShare: total > 0 ? (cost[k] ?? 0) / total : 0,
                        devices: devices[k] ?? [:])
        }.sorted { $0.costShare > $1.costShare }
        return Report(functionName: functionName, operationCount: opCount, rows: rows,
                      cpuCostShare: total > 0 ? cpuCost / total : 0,
                      cpuOperations: cpuOps.map { String(format: "%@ (%.2f%%)", $0.0, total > 0 ? $0.1 / total * 100 : 0) },
                      loadSeconds: loadSeconds)
    }
}
