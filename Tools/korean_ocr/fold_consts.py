import sys, onnx
from onnx import numpy_helper
m = onnx.load(sys.argv[1]); g = m.graph
inits = {}
keep = []
for n in g.node:
    if n.op_type == "Constant" and len(n.output) == 1:
        attr = {a.name: a for a in n.attribute}
        if "value" in attr:
            t = onnx.TensorProto(); t.CopyFrom(attr["value"].t); t.name = n.output[0]
            inits[t.name] = t; continue
    keep.append(n)
changed = True
while changed:
    changed = False; nxt = []
    for n in keep:
        if n.op_type == "Identity" and n.input[0] in inits:
            t = onnx.TensorProto(); t.CopyFrom(inits[n.input[0]]); t.name = n.output[0]
            inits[t.name] = t; changed = True; continue
        nxt.append(n)
    keep = nxt
del g.node[:]; g.node.extend(keep)
g.initializer.extend(inits.values())
onnx.checker.check_model(m)
onnx.save(m, sys.argv[2])
print("initializers", len(g.initializer), "nodes", len(g.node))
