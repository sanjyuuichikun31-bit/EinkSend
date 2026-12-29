import subprocess,sys
img=subprocess.check_output(['java','-cp','local-build','local.einksend.preview.QRTest']+sys.argv[1:])
m=[[int(img[(y*10+45)*410+x*10+45]==0) for x in range(33)] for y in range(33)]
bits=[]
for i,col in enumerate([32,30,28,26,24,22,20,18,16,14,12,10,8,5,3,1]):
    for y in (range(33) if i%2 else reversed(range(33))):
        for x in [col,col-1]:
            if x==6 or y==6 or (x<9 and y<9) or (x>=25 and y<9) or (x<9 and y>=25) or (24<=x<=28 and 24<=y<=28):continue
            bits.append(m[y][x]^int((x+y)%2==0))
assert len(bits)==807 and not any(bits[800:])
assert sum(m[y][8]<<i for i,y in enumerate([0,1,2,3,4,5,7,8]+list(range(26,33))))==0x77c4
s=''.join(map(str,bits))
words=[int(s[i:i+8],2) for i in range(0,800,8)]
powers=[1]
for i in range(254):
    p=powers[-1]*2
    powers.append(p if p<256 else p^285)
for root in range(20):
    v=0
    for a in words:
        if v: v=powers[(powers.index(v)+root)%255]
        v^=a
    assert not v
if len(sys.argv)>1:
    assert int(s[:4],2)==4
    length=int(s[4:12],2)
    msg=bytes(int(s[i:i+8],2) for i in range(12,12+length*8,8)).decode()
    assert msg==sys.argv[1]
    print('PASS QR byte mode, payload, 20 ECC syndromes')
    exit()
assert int(s[:4],2)==2 and int(s[4:13],2)==84
abc='0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:'
msg=''.join(abc[n] for i in range(13,13+42*11,11) for n in divmod(int(s[i:i+11],2),45))
assert msg=='ES1:01234567:'+'ABCD0123'*8+':012345'
print('PASS QR format, payload, 20 ECC syndromes')
