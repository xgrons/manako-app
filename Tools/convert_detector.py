import sys, time, numpy as np, torch, coremltools as ct
from transformers import RTDetrV2ForObjectDetection
import onnxruntime as ort

m = RTDetrV2ForObjectDetection.from_pretrained("hf_model", anchor_image_size=[640, 640]).eval()
class Wrap(torch.nn.Module):
    def __init__(s, m): super().__init__(); s.m = m
    def forward(s, x):
        o = s.m(pixel_values=x)
        return o.logits, o.pred_boxes
w = Wrap(m).eval()
torch.manual_seed(0)
x = torch.rand(1, 3, 640, 640)
with torch.no_grad():
    ref_logits, ref_boxes = w(x)
    traced = torch.jit.trace(w, x, strict=False)
t0 = time.time()
mlm = ct.convert(traced, inputs=[ct.TensorType(name="pixel_values", shape=x.shape)],
                 outputs=[ct.TensorType(name="logits"), ct.TensorType(name="pred_boxes")],
                 convert_to="mlprogram", compute_precision=ct.precision.FLOAT16,
                 minimum_deployment_target=ct.target.iOS17)
print("convert s", round(time.time()-t0,1))
mlm.save("ComicTextDetector.mlpackage")
out = mlm.predict({"pixel_values": x.numpy()})
def cmp(name, a, b):
    a, b = np.asarray(a, np.float32), np.asarray(b, np.float32)
    print(name, "max_abs_diff", float(np.abs(a-b).max()), "mean", float(np.abs(a-b).mean()))
cmp("logits", out["logits"], ref_logits.numpy()); cmp("boxes", out["pred_boxes"], ref_boxes.numpy())
# top-query agreement
rs = ref_logits.sigmoid().max(-1).values[0].numpy(); cs = 1/(1+np.exp(-np.asarray(out["logits"],np.float32)))[0].max(-1)
print("top20 query overlap", len(set(np.argsort(-rs)[:20]) & set(np.argsort(-cs)[:20])), "/20")
for f in ["detector_int8.onnx", "detector-v4-s_int8.onnx"]:
    s = ort.InferenceSession("hf_model/"+f)
    print(f, [(i.name, i.shape) for i in s.get_inputs()], [(o.name, o.shape) for o in s.get_outputs()])
