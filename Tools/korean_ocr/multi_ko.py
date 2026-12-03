import sys, os, shutil, onnx, torch, coremltools as ct, numpy as np
from onnx2torch import convert
src, outdir = sys.argv[1], sys.argv[2]
m = convert(onnx.load(src)).eval()
desc = ct.utils.MultiFunctionDescriptor()
paths = []
for W in [320, 480, 640, 800]:
    ex = torch.rand(1, 3, 48, W)
    traced = torch.jit.trace(m, ex)
    ml = ct.convert(traced, inputs=[ct.TensorType(name="x", shape=(1, 3, 48, W))], outputs=[ct.TensorType(name="probs")],
                    minimum_deployment_target=ct.target.iOS18, compute_precision=ct.precision.FLOAT32)
    p = os.path.join(outdir, f"ko_{W}.mlpackage"); shutil.rmtree(p, ignore_errors=True); ml.save(p); paths.append(p)
    desc.add_function(p, src_function_name="main", target_function_name=f"w{W}")
    with torch.no_grad(): ref = m(ex).numpy()
    print(W, "argmax agree", float((ml.predict({"x": ex.numpy()})["probs"].argmax(-1) == ref.argmax(-1)).mean()))
desc.default_function_name = "w320"
out = os.path.join(outdir, "KoreanOCR.mlpackage"); shutil.rmtree(out, ignore_errors=True)
ct.utils.save_multifunction(desc, out)
for p in paths: shutil.rmtree(p)
for W in [320, 800]:
    f = ct.models.MLModel(out, function_name=f"w{W}")
    print("multifunction", W, f.predict({"x": np.zeros((1, 3, 48, W), np.float32)})["probs"].shape)
