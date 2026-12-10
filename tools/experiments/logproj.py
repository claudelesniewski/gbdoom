# Check: projection via 16-bit log/exp ROM tables (as an SM83 would do it)
# vs exact float. Screen 160 wide, 90deg FOV, view 96 tall.
import math, random
FRAC=11                      # log2 stored as 5.11 fixed in 16 bits
def LOG(x):  # table: 16-bit unsigned int -> round(log2(x)*2^FRAC)
    return round(math.log2(x)*(1<<FRAC)) if x>0 else -10**9
def EXP88(L): # table: log value (biased) -> 8.8 fixed result (as ROM table)
    return round(2**(L/(1<<FRAC))*256)
random.seed(1)
W=160; CX=80; F=80  # focal = W/2 for 90deg
worst=0; errs=[]
for _ in range(200000):
    # view-space vertex: X lateral, Z depth (integer map units, as after 16-bit rotate)
    Z=random.randint(4,4000); X=random.randint(-Z,Z)
    exact=CX+F*X/Z
    if X==0: approx=CX
    else:
        L=LOG(abs(X))+LOG(F)-LOG(Z)            # all table lookups + adds
        v=EXP88(L)/256.0
        approx=CX+(v if X>0 else -v)
    e=abs(exact-approx); errs.append(e); worst=max(worst,e)
errs.sort()
print("screen-x error px: median %.4f  p99 %.4f  max %.4f"%(errs[len(errs)//2],errs[int(len(errs)*.99)],worst))
# wall height: y = CY - H*F/Z ; H in [-512,512]
worst=0
for _ in range(200000):
    Z=random.randint(4,4000); H=random.randint(1,512)
    exact=F*H/Z
    approx=EXP88(LOG(H)+LOG(F)-LOG(Z))/256
    worst=max(worst,abs(exact-approx)) if exact<200 else worst
print("wall-edge y error px (on-screen): max %.4f"%worst)
