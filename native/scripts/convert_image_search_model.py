"""Reproduce DaBin's optional MIT TinyCLIP Core ML assets from pinned safetensors."""
from pathlib import Path
import hashlib,json,time
import numpy as np
import torch
import coremltools as ct
from transformers import CLIPModel
from tokenizers import Tokenizer
from PIL import Image
import argparse
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--work-dir',type=Path,required=True)
root=parser.parse_args().work_dir.resolve()
assert hashlib.sha256((root/'model.safetensors').read_bytes()).hexdigest()=='112bdfb07ebc8994e9afba7a2a314e278493a675033595cf48e54cf8a17ae587'
torch.set_num_threads(2)
model=CLIPModel.from_pretrained(root,local_files_only=True,attn_implementation='eager').eval()
class ImageEncoder(torch.nn.Module):
 def __init__(self,m):
  super().__init__();self.m=m
  self.register_buffer('mean',torch.tensor([.48145466,.4578275,.40821073]).view(1,3,1,1))
  self.register_buffer('std',torch.tensor([.26862954,.26130258,.27577711]).view(1,3,1,1))
 def forward(self,pixels):
  value=self.m.get_image_features((pixels-self.mean)/self.std)
  return value/value.norm(p=2,dim=-1,keepdim=True)
class TextEncoder(torch.nn.Module):
 def __init__(self,m): super().__init__();self.m=m
 def forward(self,tokens):
  value=self.m.get_text_features(tokens.to(torch.int64))
  return value/value.norm(p=2,dim=-1,keepdim=True)
assets=root/'model-assets';assets.mkdir(exist_ok=True)
reports={}
tokenizer=Tokenizer.from_file(str(root/'tokenizer.json'));tokenizer.enable_truncation(max_length=77);tokenizer.enable_padding(length=77,pad_id=49407,pad_token='<|endoftext|>')
phrases=['a photo of a dog','a red flower','mountains by the sea','café résumé','שלום עולם','a happy 👩🏽‍💻',' '.join(['cat']*100)]
fixtures=[{'text':t,'tokens':tokenizer.encode(t).ids} for t in phrases]
(root/'tokenizer-parity.json').write_text(json.dumps(fixtures,ensure_ascii=False,indent=2))
for name,module,input_type,sample in [
 ('image',ImageEncoder(model).eval(),ct.ImageType(name='image',shape=(1,3,224,224),scale=1/255),torch.rand(1,3,224,224)),
 ('text',TextEncoder(model).eval(),ct.TensorType(name='tokens',shape=(1,77),dtype=np.int32),torch.tensor([fixtures[0]['tokens']],dtype=torch.int32))]:
 started=time.monotonic()
 traced=torch.jit.trace(module,sample)
 converted=ct.convert(traced,inputs=[input_type],outputs=[ct.TensorType(name='embedding',dtype=np.float32)],convert_to='mlprogram',minimum_deployment_target=ct.target.macOS14,compute_precision=ct.precision.FLOAT16)
 converted.author='Microsoft Research; Core ML conversion by DaBin'
 converted.license='MIT; see TinyCLIP notice'
 converted.short_description='Local image search '+name+' encoder, TinyCLIP ViT-39M/16 Text-19M, pinned 07a4b0bc'
 package=assets/(name+'.mlpackage')
 if package.exists():
  import shutil;shutil.rmtree(package)
 converted.save(str(package))
 loaded=ct.models.MLModel(str(package),compute_units=ct.ComputeUnit.CPU_AND_NE)
 cosines=[];times=[]
 for i in range(3):
  if name=='image':
   pixels=np.random.default_rng(i).integers(0,256,(224,224,3),dtype=np.uint8)
   value={'image':Image.fromarray(pixels)};expected=module(torch.from_numpy(pixels.transpose(2,0,1).copy()).unsqueeze(0).float()/255).detach().numpy().ravel()
  else:
   ids=np.array([fixtures[i]['tokens']],dtype=np.int32);value={'tokens':ids};expected=module(torch.from_numpy(ids)).detach().numpy().ravel()
  before=time.monotonic();actual=loaded.predict(value)['embedding'].ravel();times.append(time.monotonic()-before)
  cosine=float(np.dot(actual,expected)/(np.linalg.norm(actual)*np.linalg.norm(expected)));cosines.append(cosine)
 assert min(cosines)>.999,cosines
 reports[name]={'conversionSeconds':time.monotonic()-started,'cosines':cosines,'predictionSeconds':times}
manifest={}
for name in ['image','text']:
 for f in (assets/(name+'.mlpackage')).rglob('*'):
  if f.is_file(): manifest[str(f.relative_to(assets))]={'bytes':f.stat().st_size,'sha256':hashlib.sha256(f.read_bytes()).hexdigest()}
manifest['tokenizer.json']={'bytes':(root/'tokenizer.json').stat().st_size,'sha256':hashlib.sha256((root/'tokenizer.json').read_bytes()).hexdigest()}
(assets/'manifest.json').write_text(json.dumps(manifest,indent=2))
(root/'conversion-verification.json').write_text(json.dumps(reports,indent=2))
print(json.dumps(reports,indent=2),flush=True)
