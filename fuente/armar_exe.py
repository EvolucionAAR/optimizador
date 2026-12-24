import struct, sys
ps1_path, ico_path, out_path = sys.argv[1:4]
IMAGE_BASE=0x140000000; SA=0x1000; FA=0x200
def align(x,a): return (x+a-1)//a*a
MARK=b'#OPTPC#PAYLOAD#'

script = (
"$d=Join-Path $env:LOCALAPPDATA 'OptimizadorPC\\app';"
"$f=Join-Path $d 'Optimizador_PC.ps1';"
"try{"
"$null=New-Item -ItemType Directory -Force -Path $d -ErrorAction Stop;"
"$b=[IO.File]::ReadAllBytes($env:OPTPC_EXE);"
"$t=[Text.Encoding]::GetEncoding(28591).GetString($b);"
"$m='#OPTPC#'+'PAYLOAD#';"
"$i=$t.LastIndexOf($m)+$m.Length;"
"$p=New-Object byte[] ($b.Length-$i);"
"[Array]::Copy($b,$i,$p,0,$p.Length);"
"$o=$null;if(Test-Path -LiteralPath $f){$o=[IO.File]::ReadAllBytes($f)};"
"if(($null -eq $o) -or ([Convert]::ToBase64String($o) -ne [Convert]::ToBase64String($p))){[IO.File]::WriteAllBytes($f,$p)};"
"& $f"
"}catch{"
"$e=Join-Path $d 'error.txt';"
"$n=[Environment]::NewLine;"
"[IO.File]::WriteAllText($e,('Hubo un problema. Sacale una captura a esto y mandasela a Claude:'+$n+$n+($_|Out-String)));"
"Start-Process notepad.exe -ArgumentList $e"
"}")
assert '"' not in script
cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "' + script + '"'
assert len(cmd) < 32000

# ---------- secciones ----------
RVA_TEXT=0x1000; RVA_RDATA=0x2000
# .rdata: importaciones + nombre de variable
funcs=['GetModuleFileNameW','SetEnvironmentVariableW','CreateProcessW','ExitProcess']
rd=bytearray()
desc_off=0; rd+=b'\0'*40           # 1 descriptor + nulo
ilt_off=len(rd); rd+=b'\0'*8*(len(funcs)+1)
iat_off=len(rd); rd+=b'\0'*8*(len(funcs)+1)
hint_offs=[]
for fn in funcs:
    if len(rd)%2: rd+=b'\0'
    hint_offs.append(len(rd)); rd+=struct.pack('<H',0)+fn.encode()+b'\0'
if len(rd)%2: rd+=b'\0'
dll_off=len(rd); rd+=b'KERNEL32.dll\0'
while len(rd)%8: rd+=b'\0'
env_off=len(rd); rd+='OPTPC_EXE\0'.encode('utf-16-le')
for i,h in enumerate(hint_offs):
    struct.pack_into('<Q',rd,ilt_off+8*i,RVA_RDATA+h)
    struct.pack_into('<Q',rd,iat_off+8*i,RVA_RDATA+h)
struct.pack_into('<IIIII',rd,0,RVA_RDATA+ilt_off,0,0,RVA_RDATA+dll_off,RVA_RDATA+iat_off)
RVA_DATA=RVA_RDATA+align(len(rd),SA)
iat={fn:RVA_RDATA+iat_off+8*i for i,fn in enumerate(funcs)}
ENV=RVA_RDATA+env_off
# .data: línea de comando (modificable), ruta, STARTUPINFOW, PROCESS_INFORMATION
da=bytearray()
cmd_off=0; da+=(cmd+'\0').encode('utf-16-le')
while len(da)%16: da+=b'\0'
buf_off=len(da); da+=b'\0'*(2048*2)
si_off=len(da); da+=struct.pack('<I',104)+b'\0'*100
pi_off=len(da); da+=b'\0'*24
CMD=RVA_DATA+cmd_off; BUF=RVA_DATA+buf_off; SI=RVA_DATA+si_off; PI=RVA_DATA+pi_off
RVA_RSRC=RVA_DATA+align(len(da),SA)

# ---------- código ----------
code=bytearray()
def emit(b): code.extend(b)
def rip(prefix,target,tail=b''):
    # instrucción con disp32 relativo a RIP
    nxt=RVA_TEXT+len(code)+len(prefix)+4+len(tail)
    emit(prefix+struct.pack('<i',target-nxt)+tail)
emit(b'\x48\x81\xEC\x88\x00\x00\x00')     # sub rsp,0x88
emit(b'\x31\xC9')                          # xor ecx,ecx
rip(b'\x48\x8D\x15',BUF)                   # lea rdx,[buf]
emit(b'\x41\xB8\x00\x08\x00\x00')          # mov r8d,2048
rip(b'\xFF\x15',iat['GetModuleFileNameW'])
rip(b'\x48\x8D\x0D',ENV)                   # lea rcx,[env]
rip(b'\x48\x8D\x15',BUF)                   # lea rdx,[buf]
rip(b'\xFF\x15',iat['SetEnvironmentVariableW'])
emit(b'\x31\xC9')                          # xor ecx,ecx
rip(b'\x48\x8D\x15',CMD)                   # lea rdx,[cmd]
emit(b'\x45\x31\xC0\x45\x31\xC9')          # xor r8d,r8d ; xor r9d,r9d
emit(b'\x48\xC7\x44\x24\x20'+struct.pack('<i',0))
emit(b'\x48\xC7\x44\x24\x28'+struct.pack('<i',0x08000000))   # CREATE_NO_WINDOW
emit(b'\x48\xC7\x44\x24\x30'+struct.pack('<i',0))
emit(b'\x48\xC7\x44\x24\x38'+struct.pack('<i',0))
rip(b'\x48\x8D\x05',SI); emit(b'\x48\x89\x44\x24\x40')
rip(b'\x48\x8D\x05',PI); emit(b'\x48\x89\x44\x24\x48')
rip(b'\xFF\x15',iat['CreateProcessW'])
emit(b'\x31\xC9')
rip(b'\xFF\x15',iat['ExitProcess'])
emit(b'\xCC')

# ---------- recursos: íconos + manifiesto + versión ----------
ico=open(ico_path,'rb').read()
_,_,cnt=struct.unpack_from('<HHH',ico,0)
icons=[];grp=struct.pack('<HHH',0,1,cnt)
for i in range(cnt):
    w,h,c,r,pl,bc,sz,off=struct.unpack_from('<BBBBHHII',ico,6+16*i)
    icons.append(ico[off:off+sz])
    grp+=struct.pack('<BBBBHHIH',w,h,c,r,pl,bc,sz,i+1)
manifest=b'''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity version="2.0.0.0" processorArchitecture="amd64" name="OptimizadorPC.app" type="win32"/>
  <description>Optimizador</description>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security><requestedPrivileges>
      <requestedExecutionLevel level="requireAdministrator" uiAccess="false"/>
    </requestedPrivileges></security>
  </trustInfo>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1"><application>
    <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
  </application></compatibility>
</assembly>
'''
def vs_node(key,value=b'',vtype=0,children=b'',wlen=None):
    k=(key+'\0').encode('utf-16-le')
    hdr_len=6+len(k); pad1=(4-hdr_len%4)%4
    body=value; vp=(4-len(body)%4)%4 if children else 0
    total=hdr_len+pad1+len(body)+vp+len(children)
    vl=wlen if wlen is not None else len(value)
    return struct.pack('<HHH',total,vl,vtype)+k+b'\0'*pad1+body+b'\0'*vp+children
def pad4(b): return b+b'\0'*((4-len(b)%4)%4)
def vs_string(k,v):
    val=(v+'\0').encode('utf-16-le')
    return pad4(vs_node(k,val,1,wlen=len(v)+1))
strs=[('CompanyName','EvolucionAAR'),('LegalCopyright','EvolucionAAR'),('FileDescription','Optimizador'),('FileVersion','2.0.0.0'),
      ('InternalName','Optimizador'),('OriginalFilename','Optimizador.exe'),
      ('ProductName','Optimizador'),('ProductVersion','2.0.0.0')]
st=pad4(vs_node('0C0A04B0',b'',1,b''.join(vs_string(k,v) for k,v in strs)))
sfi=pad4(vs_node('StringFileInfo',b'',1,st))
var=pad4(vs_node('Translation',struct.pack('<HH',0x0C0A,1200),0))
vfi=pad4(vs_node('VarFileInfo',b'',1,var))
ffi=struct.pack('<13I',0xFEEF04BD,0x10000,0x20000,0,0x20000,0,0x3F,0,0x40004,1,0,0,0)
version=vs_node('VS_VERSION_INFO',ffi,0,sfi+vfi)

res={3:[(i+1,d) for i,d in enumerate(icons)],14:[(1,grp)],16:[(1,version)],24:[(1,manifest)]}
# directorio
types=sorted(res)
dirs=bytearray(); 
def dir_hdr(n): return struct.pack('<IIHHHH',0,0,0,0,0,n)
root_size=16+8*len(types)
name_dirs_size=sum(16+8*len(res[t]) for t in types)
lang_dirs_size=sum(16+8 for t in types for _ in res[t])
data_entries_off=root_size+name_dirs_size+lang_dirs_size
n_items=sum(len(res[t]) for t in types)
data_start=align(data_entries_off+16*n_items,8)
root=bytearray(dir_hdr(len(types))); names=bytearray(); langs=bytearray(); entries=bytearray(); blob=bytearray()
name_off=root_size; lang_off=root_size+name_dirs_size; item=0
for t in types:
    root+=struct.pack('<II',t,0x80000000|(name_off+len(names)))
    nd=bytearray(dir_hdr(len(res[t])))
    base_names=len(names); names+=b'\0'*(16+8*len(res[t]))
    for j,(rid,data) in enumerate(res[t]):
        lo=lang_off+len(langs)
        struct.pack_into('<II',names,base_names+16+8*j,rid,0x80000000|lo)
        eoff=data_entries_off+16*item
        langs+=dir_hdr(1)+struct.pack('<II',0x0C0A if t==16 else 0,eoff)
        boff=data_start+len(blob)
        entries+=struct.pack('<IIII',RVA_RSRC+boff,len(data),0,0)
        blob+=data; 
        while len(blob)%8: blob+=b'\0'
        item+=1
    names[base_names:base_names+16]=nd[:16]
rs=bytearray(root+names+langs+entries)
rs+=b'\0'*(data_start-len(rs)); rs+=blob

# ---------- encabezados ----------
secs=[('.text',code,RVA_TEXT,0x60000020),('.rdata',rd,RVA_RDATA,0x40000040),
      ('.data',da,RVA_DATA,0xC0000040),('.rsrc',rs,RVA_RSRC,0x40000040)]
hdr_size=align(0x40+4+20+240+40*len(secs),FA)
raw=hdr_size; table=[]
for n,b,rva,ch in secs:
    rsz=align(len(b),FA); table.append((n,b,rva,ch,raw,rsz)); raw+=rsz
size_image=align(RVA_RSRC+len(rs),SA)
dos=bytearray(0x40); dos[0:2]=b'MZ'; struct.pack_into('<I',dos,0x3C,0x40)
coff=struct.pack('<HHIIIHH',0x8664,len(secs),0,0,0,240,0x0023)
dd=[(0,0)]*16
dd[1]=(RVA_RDATA+desc_off,40); dd[2]=(RVA_RSRC,len(rs)); dd[12]=(RVA_RDATA+iat_off,8*(len(funcs)+1))
opt=struct.pack('<HBBIIIII',0x20B,14,0,align(len(code),FA),
                align(len(rd),FA)+align(len(da),FA)+align(len(rs),FA),0,RVA_TEXT,RVA_TEXT)
opt+=struct.pack('<QIIHHHHHHIIIIHHQQQQII',IMAGE_BASE,SA,FA,6,0,2,0,6,0,0,size_image,hdr_size,0,
                 2,0x8100,0x100000,0x1000,0x100000,0x1000,0,16)
for a,b in dd: opt+=struct.pack('<II',a,b)
assert len(opt)==240
sh=b''
for n,b,rva,ch,ro,rsz in table:
    sh+=struct.pack('<8sIIIIIIHHI',n.encode(),len(b),rva,rsz,ro,0,0,0,0,ch)
img=bytearray(dos+b'PE\0\0'+coff+opt+sh); img+=b'\0'*(hdr_size-len(img))
for n,b,rva,ch,ro,rsz in table: img+=bytes(b)+b'\0'*(rsz-len(b))
# suma de verificación
def checksum(data,off):
    s=0; d=bytes(data)+(b'\0' if len(data)%2 else b'')
    for i in range(0,len(d),2):
        if i==off or i==off+2: continue
        s+=d[i]|(d[i+1]<<8); s=(s&0xffff)+(s>>16)
    s=(s&0xffff)+(s>>16)
    return (s+len(data))&0xffffffff
payload=open(ps1_path,'rb').read()
img+=MARK+payload
ck_off=0x40+4+20+64
struct.pack_into('<I',img,ck_off,checksum(img,ck_off))
open(out_path,'wb').write(img)
print('ok',len(img),'código',len(code))
