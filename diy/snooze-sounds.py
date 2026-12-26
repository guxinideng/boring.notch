# 推迟提醒时的声音，全部由算式合成。用法：python3 make.py 输出文件夹
import numpy as np, wave, sys, os
sr=48000; rng=np.random.default_rng(7); out=sys.argv[1]
def save(name,x):
    x=x/np.abs(x).max()*.8; k=int(.004*sr); x[-k:]*=np.linspace(1,0,k)[:,None]
    os.makedirs(out,exist_ok=True)
    with wave.open(f'{out}/{name}.wav','wb') as w: w.setnchannels(x.shape[1]); w.setsampwidth(2); w.setframerate(sr); w.writeframes((x*32767).astype('<i2').tobytes())
def tick(f,d=.09):
    u=np.arange(int(d*sr))/sr
    # 笔记本喇叭放不出太低的声音，加一层高一倍半的，才听得见「嗒」
    return (np.sin(2*np.pi*f*u)*np.exp(-u*75)+.45*np.sin(2*np.pi*f*3.02*u)*np.exp(-u*110)+.35*rng.standard_normal(len(u))*np.exp(-u*420))*np.minimum(1,u/.0008)
for i,f in enumerate((160,190,215,242)): t=tick(f); save(f'SnoozeTick{i}',np.stack([t,t],1))
n=int(1.1*sr); u=np.arange(n)/sr; x=np.zeros((n,2))
for at,f,g in ((0,150,.8),(.09,150,.8)): t=tick(f); i=int(at*sr); x[i:i+len(t)]+=t[:,None]*g
bell=sum(a*np.sin(2*np.pi*880*m*u)*np.exp(-u*(5+3*m)) for m,a in ((1,1),(2.01,.3),(3.02,.1)))*np.minimum(1,u/.004)
m=int(.8*sr); L=1<<18
for c in (0,1):
    ir=rng.standard_normal(m)*np.exp(-np.arange(m)/sr*6); ir=np.convolve(ir,np.ones(6)/6,'same'); ir/=np.sqrt((ir**2).sum())
    x[:,c]+=.16*bell+.12*np.fft.irfft(np.fft.rfft(bell,L)*np.fft.rfft(ir,L),L)[:n]
x*=np.minimum(1,(1.1-u)/.35)[:,None]; save('SnoozeSet',x)
