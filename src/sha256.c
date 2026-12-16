#include "sha256.h"
#include <string.h>

static const uint32_t constants[64] = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
};
static uint32_t rotate(uint32_t x, unsigned n) { return (x >> n) | (x << (32 - n)); }
static void transform(Sha256 *ctx, const unsigned char *block) {
  uint32_t w[64];
  for (unsigned i=0;i<16;i++) w[i]=((uint32_t)block[4*i]<<24)|((uint32_t)block[4*i+1]<<16)|((uint32_t)block[4*i+2]<<8)|block[4*i+3];
  for (unsigned i=16;i<64;i++) {
    uint32_t a=w[i-15], b=w[i-2];
    w[i]=w[i-16]+(rotate(a,7)^rotate(a,18)^(a>>3))+w[i-7]+(rotate(b,17)^rotate(b,19)^(b>>10));
  }
  uint32_t a=ctx->state[0],b=ctx->state[1],c=ctx->state[2],d=ctx->state[3],e=ctx->state[4],f=ctx->state[5],g=ctx->state[6],h=ctx->state[7];
  for (unsigned i=0;i<64;i++) {
    uint32_t s1=rotate(e,6)^rotate(e,11)^rotate(e,25);
    uint32_t choice=(e&f)^(~e&g);
    uint32_t t1=h+s1+choice+constants[i]+w[i];
    uint32_t s0=rotate(a,2)^rotate(a,13)^rotate(a,22);
    uint32_t majority=(a&b)^(a&c)^(b&c);
    uint32_t t2=s0+majority;
    h=g;g=f;f=e;e=d+t1;d=c;c=b;b=a;a=t1+t2;
  }
  ctx->state[0]+=a;ctx->state[1]+=b;ctx->state[2]+=c;ctx->state[3]+=d;
  ctx->state[4]+=e;ctx->state[5]+=f;ctx->state[6]+=g;ctx->state[7]+=h;
}
void sha256_init(Sha256 *ctx) {
  static const uint32_t initial[8]={0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
  memcpy(ctx->state,initial,sizeof(initial));ctx->bits=0;ctx->used=0;
}
void sha256_update(Sha256 *ctx, const void *data, size_t size) {
  const unsigned char *p=data;
  while(size) {
    size_t take=64-ctx->used;if(take>size)take=size;
    memcpy(ctx->buffer+ctx->used,p,take);ctx->used+=take;p+=take;size-=take;
    ctx->bits+=(uint64_t)take*8;
    if(ctx->used==64){transform(ctx,ctx->buffer);ctx->used=0;}
  }
}
void sha256_final(Sha256 *ctx, unsigned char out[32]) {
  uint64_t bits=ctx->bits;
  unsigned char marker=0x80,zero=0;
  sha256_update(ctx,&marker,1);
  while(ctx->used!=56)sha256_update(ctx,&zero,1);
  unsigned char len[8];for(int i=7;i>=0;i--){len[i]=(unsigned char)bits;bits>>=8;}
  sha256_update(ctx,len,8);
  for(unsigned i=0;i<8;i++)for(unsigned j=0;j<4;j++)out[i*4+j]=(unsigned char)(ctx->state[i]>>(24-8*j));
}
void sha256_hex(const unsigned char hash[32],char out[65]) {
  static const char digits[]="0123456789abcdef";
  for(unsigned i=0;i<32;i++){out[i*2]=digits[hash[i]>>4];out[i*2+1]=digits[hash[i]&15];}
  out[64]=0;
}
int sha256_file(const char *path,char out[65]){
  FILE *f=fopen(path,"rb");if(!f)return -1;
  Sha256 ctx;sha256_init(&ctx);
  unsigned char buffer[32768];size_t n;
  while((n=fread(buffer,1,sizeof(buffer),f))>0)sha256_update(&ctx,buffer,n);
  int error=ferror(f);if(fclose(f)!=0)error=1;if(error)return -1;
  unsigned char digest[32];sha256_final(&ctx,digest);sha256_hex(digest,out);return 0;
}
