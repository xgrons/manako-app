import sys, torch, numpy as np, coremltools as ct
S = int(sys.argv[1]) if len(sys.argv) > 1 else 512
m = torch.jit.load("anime-manga-big-lama.pt", map_location="cpu").eval()
class W(torch.nn.Module):
    def __init__(s, m): super().__init__(); s.m = m
    def forward(s, image, mask):
        return torch.clamp(s.m(image, mask), 0, 1)
img = torch.rand(1,3,S,S); msk = (torch.rand(1,1,S,S) > 0.9).float()
with torch.no_grad():
    ref = m(img, msk); print("pt out", ref.shape, float(ref.min()), float(ref.max()))
tr = torch.jit.trace(W(m), (img, msk), check_trace=False)
for prec, name in ((ct.precision.FLOAT16, "fp16"), (ct.precision.FLOAT32, "fp32")):
    ml = ct.convert(tr, convert_to="mlprogram", compute_precision=prec, minimum_deployment_target=ct.target.iOS17,
        inputs=[ct.TensorType(name="image", shape=(1,3,S,S)), ct.TensorType(name="mask", shape=(1,1,S,S))],
        outputs=[ct.TensorType(name="output")])
    ml.save(f"MangaLaMa{S}_{name}.mlpackage")
    out = ml.predict({"image": img.numpy(), "mask": msk.numpy()})["output"]
    print(name, "max abs diff vs torch", float(np.abs(out - torch.clamp(ref,0,1).numpy()).max()), "mean", float(np.abs(out - torch.clamp(ref,0,1).numpy()).mean()))
