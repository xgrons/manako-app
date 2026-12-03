import json, glob, torch, numpy as np, coremltools as ct, time
from PIL import Image
import coremltools.converters.mil.frontend.torch.ops as _ops
_orig_cast=_ops._cast
def _cast(context, node, dtype, dtype_name):
    x=_ops._get_inputs(context, node, expected=1)[0]
    if x.can_be_folded_to_const() and hasattr(x.val,'item') and getattr(x.val,'size',1)==1 and not isinstance(x.val, dtype):
        from coremltools.converters.mil import Builder as mb
        context.add(mb.const(val=dtype(x.val.item()), name=node.name)); return
    return _orig_cast(context, node, dtype, dtype_name)
_ops._cast=_cast
from transformers import AutoTokenizer, VisionEncoderDecoderModel, AutoImageProcessor
M='kha-white/manga-ocr-base'; L=96
tok=AutoTokenizer.from_pretrained(M); proc=AutoImageProcessor.from_pretrained(M); model=VisionEncoderDecoderModel.from_pretrained(M).eval()
class Enc(torch.nn.Module):
    def __init__(s,m): super().__init__(); s.e=m.encoder
    def forward(s, image):  # image: 0..1 RGB [1,3,224,224]; normalise inside
        return s.e(pixel_values=(image-0.5)/0.5).last_hidden_state
class Dec(torch.nn.Module):
    def __init__(s,m): super().__init__(); s.d=m.decoder
    def forward(s, ids, enc):
        # Causal mask only: padding sits after the current position, so causality already hides it.
        # Built by hand (additive, fp16-safe) so the HF mask helpers (new_ones etc.) aren't traced.
        n=ids.shape[1]
        causal=torch.triu(torch.full((n,n), -6.0e4), diagonal=1)[None,None]
        enc_mask=torch.zeros(1,1,1,enc.shape[1])
        b=s.d.bert
        x=b.embeddings(input_ids=ids.long())
        for layer in b.encoder.layer:
            x=layer(x, attention_mask=causal, encoder_hidden_states=enc, encoder_attention_mask=enc_mask)
            x=x[0] if isinstance(x,(tuple,list)) else x
        return s.d.cls(x)
enc=Enc(model).eval(); dec=Dec(model).eval()
x=torch.rand(1,3,224,224); 
with torch.no_grad(): h=enc(x)
ids=torch.zeros(1,L,dtype=torch.int32); ids[0,0]=2; ids[0,1]=100
te=torch.jit.trace(enc,(x,),check_trace=False); td=torch.jit.trace(dec,(ids,h),check_trace=False)
me=ct.convert(te, convert_to='mlprogram', compute_precision=ct.precision.FLOAT16, minimum_deployment_target=ct.target.iOS17,
    inputs=[ct.TensorType(name='image', shape=(1,3,224,224))], outputs=[ct.TensorType(name='hidden', dtype=np.float16)])
md=ct.convert(td, convert_to='mlprogram', compute_precision=ct.precision.FLOAT16, minimum_deployment_target=ct.target.iOS17,
    inputs=[ct.TensorType(name='ids', shape=(1,L), dtype=np.int32), ct.TensorType(name='hidden', shape=(1,197,768), dtype=np.float16)],
    outputs=[ct.TensorType(name='logits', dtype=np.float32)])
me.save('MangaOCREncoder.mlpackage'); md.save('MangaOCRDecoder.mlpackage')
open('vocab.txt','w').write('\n'.join(tok.convert_ids_to_tokens(list(range(len(tok.vocab)))))+'\n')
# parity: greedy with core ml vs torch on real crops
def post(t): return ''.join(t.split()).replace('…','...')
same=0; n=0; te_=[]; td_=[]
for cu in (ct.ComputeUnit.ALL, ct.ComputeUnit.CPU_AND_GPU):
    E_=ct.models.MLModel('MangaOCREncoder.mlpackage', compute_units=cu); D_=ct.models.MLModel('MangaOCRDecoder.mlpackage', compute_units=cu)
    same=n=0
    for f in sorted(glob.glob('/tmp/benchja/ja-p*.json')):
        img=Image.open(f[:-4]+'png').convert('RGB')
        for b in json.load(open(f)):
            c=img.crop((max(0,b['x']-4),max(0,b['y']-4),b['x']+b['w']+4,b['y']+b['h']+4)).convert('L').convert('RGB').resize((224,224), Image.BILINEAR)
            a=(np.asarray(c,dtype=np.float32)/255).transpose(2,0,1)[None]
            with torch.no_grad():
                hh=enc(torch.from_numpy(a)); ii=torch.zeros(1,L,dtype=torch.int32); ii[0,0]=2; k=1
                while k<L:
                    nx=int(dec(ii,hh)[0,k-1].argmax()); 
                    if nx==3: break
                    ii[0,k]=nx; k+=1
            ref=post(tok.decode(ii[0,1:k].tolist(), skip_special_tokens=True))
            t=time.time(); H=E_.predict({'image':a})['hidden']; te_.append(time.time()-t)
            jj=np.zeros((1,L),np.int32); jj[0,0]=2; k=1; t=time.time()
            while k<L:
                nx=int(D_.predict({'ids':jj,'hidden':H})['logits'][0,k-1].argmax())
                if nx==3: break
                jj[0,k]=nx; k+=1
            td_.append((time.time()-t)/max(1,k))
            got=post(tok.decode(jj[0,1:k].tolist(), skip_special_tokens=True))
            n+=1; same+= got==ref
            if got!=ref: print(cu.name,'DIFF', ref, '|', got)
    print(cu.name, 'identical', same, '/', n, f'enc {np.median(te_)*1000:.0f}ms dec/step {np.median(td_)*1000:.1f}ms')
