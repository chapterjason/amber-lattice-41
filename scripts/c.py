import xml.etree.ElementTree as ET,re,glob,os,sys
root=sys.argv[1]; ex={x.lower() for x in sys.argv[2:]}
os.chdir(root)
r=ET.parse('Engine/Build/Commit.gitdeps.xml').getroot()
files={};blobs={}
for e in r.iter():
    if e.tag=='File': files[e.get('Name')]=e.get('Hash')
    elif e.tag=='Blob': blobs[e.get('Hash')]=int(e.get('Size'))
excl={f for f in files if any(p.lower() in ex for p in f.split('/')[:-1])}
hits=[]
for p in glob.glob('Engine/**/*.csproj',recursive=True)+glob.glob('Engine/**/*.props',recursive=True)+glob.glob('Engine/**/*.targets',recursive=True):
    txt=open(p,errors='ignore').read()
    for m in re.finditer(r'"([^"]+)"',txt):
        inc=m.group(1).replace('\\','/')
        if '/' not in inc or '$' in inc: continue
        full=os.path.normpath(os.path.join(os.path.dirname(p),inc)).replace('\\','/')
        if full in excl: hits.append((p,full))
kept=sum(blobs[h] for f,h in files.items() if f not in excl)
print(f"kept {kept/2**30:.1f} GiB, referenced-but-excluded: {len(hits)}")
for h in hits[:20]: print(' ',h)
sys.exit(1 if hits else 0)
