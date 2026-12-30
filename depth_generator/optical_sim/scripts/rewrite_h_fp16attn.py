"""Rewrite every function of the H+ multi-function model:
 1. scaled_dot_product_attention: the export wraps it as fp16 -> cast fp32 -> SDPA(fp32) -> cast fp16.
    Run SDPA directly on the fp16 tensors.
 2. conv_transpose with kernel == stride (no overlap): 1x1 conv to C_out*k*k channels + pixel_shuffle(k),
    mathematically identical (iPhone places all 7 conv_transpose on the CPU).
Usage: rewrite_h_fp16attn.py <src.mlpackage> <dst.mlpackage> [attn|convt|both]"""
import sys, numpy as np, coremltools as ct
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types
from coremltools.converters.mil.frontend.milproto.load import load as milproto_load
from coremltools.converters.mil.mil.passes.pass_registry import PASS_REGISTRY
src, dst = sys.argv[1:3]
mode = sys.argv[3] if len(sys.argv) > 3 else "both"
m = ct.models.MLModel(src, skip_model_load=True)
spec = m.get_spec()
default_fn = spec.description.defaultFunctionName
prog = milproto_load(model_spec=spec, specification_version=spec.specificationVersion, file_weights_dir=m.weights_dir)

def fp16_source(v):
    o = v.op
    if o is not None and o.op_type == "cast" and o.x.dtype == types.fp16:
        return o.x
    return None

for fname, f in prog.functions.items():
    n_attn = n_ct = 0
    for op in list(f.operations):
        if mode in ("attn", "both") and op.op_type == "scaled_dot_product_attention":
            q, k, v = (fp16_source(op.query), fp16_source(op.key), fp16_source(op.value))
            users = list(op.outputs[0].child_ops)
            if q is None or k is None or v is None or op.attn_mask is not None:
                print(fname, "skip sdpa", op.name); continue
            if not users or any(u.op_type != "cast" or u.dtype.val != "fp16" for u in users):
                print(fname, "skip sdpa (users)", op.name, [u.op_type for u in users]); continue
            with f:
                y = mb.scaled_dot_product_attention(query=q, key=k, value=v, before_op=op, name=op.name + "_fp16")
            for u in users:
                u.enclosing_block.replace_uses_of_var_after_op(anchor_op=u, old_var=u.outputs[0], new_var=y, force_replace=True)
            n_attn += 1
        elif mode in ("convt", "both") and op.op_type == "conv_transpose":
            s = op.strides.val.tolist(); kshape = op.weight.shape
            pad = op.pad.val.tolist() if op.pad is not None else [0, 0, 0, 0]
            g = op.groups.val if op.groups is not None else 1
            if not (kshape[2] == s[0] == kshape[3] == s[1] and not any(pad) and g == 1):
                print(fname, "skip convT", op.name); continue
            kk = s[0]; cin, cout = kshape[0], kshape[1]
            wop = op.weight.op
            W = np.asarray(wop.materialized_val_inference() if hasattr(wop, "materialized_val_inference") else op.weight.val, dtype=np.float32)
            W2 = W.transpose(1, 2, 3, 0).reshape(cout * kk * kk, cin, 1, 1)
            dt = np.float16 if op.x.dtype == types.fp16 else np.float32
            name = op.outputs[0].name
            with f:
                kw = dict(x=op.x, weight=W2.astype(dt), strides=[1, 1], pad_type="valid", before_op=op)
                if op.bias is not None:
                    kw["bias"] = np.repeat(np.asarray(op.bias.val, dtype=np.float32), kk * kk).astype(dt)
                y = mb.pixel_shuffle(x=mb.conv(**kw), upscale_factor=kk, before_op=op, name=name + "_ps")
            op.enclosing_block.replace_uses_of_var_after_op(anchor_op=op, old_var=op.outputs[0], new_var=y, force_replace=True)
            n_ct += 1
    print(f"{fname}: sdpa->fp16 {n_attn}, conv_transpose rewritten {n_ct}", flush=True)

PASS_REGISTRY["common::dead_code_elimination"](prog)
single = not spec.description.functions  # a single-function slot package ("main"), not a merged one
if not single:
    prog.default_function_name = default_fn
out = ct.convert(prog, convert_to="mlprogram", pass_pipeline=ct.PassPipeline.EMPTY,
                 compute_precision=ct.precision.FLOAT32, minimum_deployment_target=ct.target.iOS18, skip_model_load=True)
ospec = out.get_spec()
if single:
    # Keep the slot's own input/output description (names, shapes, fp16) and metadata, then save as-is.
    ospec.description.CopyFrom(spec.description)
    ct.models.MLModel(ospec, weights_dir=out.weights_dir, skip_model_load=True).save(dst)
    print("saved (single function)", dst)
    sys.exit(0)
print("converted: mlProgram functions", list(ospec.mlProgram.functions), "description functions",
      [fd.name for fd in ospec.description.functions], "default", ospec.description.defaultFunctionName)
orig = {fd.name: fd for fd in spec.description.functions}
if not ospec.description.functions:
    for name in ospec.mlProgram.functions:
        ospec.description.functions.add().CopyFrom(orig[name])
else:
    for fd in ospec.description.functions:
        if fd.name in orig:
            del fd.input[:]; fd.input.extend(orig[fd.name].input)
            del fd.output[:]; fd.output.extend(orig[fd.name].output)
del ospec.description.input[:]; del ospec.description.output[:]
ospec.description.defaultFunctionName = default_fn
ct.models.MLModel(ospec, weights_dir=out.weights_dir, skip_model_load=True, function_name=default_fn).save(dst)
print("saved", dst)
