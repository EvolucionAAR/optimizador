import base64,sys,subprocess,zipfile,os
ver=sys.argv[1]
# utf-8-sig: si el archivo trae la marca invisible al principio, se saca (si no, quedaba doble y Windows no lo abría)
s=open('principal.ps1',encoding='utf-8-sig').read().replace('##VERSION##',ver)
def b(p,binario=False):
    data=open(p,'rb').read()
    if not binario: data=data.decode('utf-8-sig').encode('utf-8')
    return base64.b64encode(data).decode()
for k,v in {"'##CODIGO_PC##'":b('app_pc.ps1'),"'##CODIGO_CEL##'":b('app_cel.ps1'),"'##IMG_PC##'":b('img/pc.png',True),"'##IMG_CEL##'":b('img/celular.png',True)}.items():
    assert s.count(k)==1; s=s.replace(k,"'"+v+"'")
open('Optimizador.ps1','w',encoding='utf-8-sig').write(s)
subprocess.run(['python3','armar_exe.py','Optimizador.ps1','Optimizador.ico','Optimizador.exe'],check=True)
with zipfile.ZipFile('Optimizador.zip','w',zipfile.ZIP_DEFLATED) as z: z.write('Optimizador.exe')
print('versión',ver,os.path.getsize('Optimizador.exe'))
