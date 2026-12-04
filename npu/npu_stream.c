#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "vip_lite.h"

static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
int main(int argc,char**argv){
  if(argc<3){fprintf(stderr,"usage: %s model.nb frame1.raw ...\n",argv[0]);return 2;}
  vip_init();
  vip_network net; vip_status_e cr=vip_create_network(argv[1],0,VIP_CREATE_NETWORK_FROM_FILE,&net); fprintf(stderr,"create=%d\n",cr); if(cr!=VIP_SUCCESS) return 1;
  vip_uint32_t nin=0,nout=0; vip_query_network(net,VIP_NETWORK_PROP_INPUT_COUNT,&nin); vip_query_network(net,VIP_NETWORK_PROP_OUTPUT_COUNT,&nout);
  vip_buffer_create_params_t p; memset(&p,0,sizeof(p)); p.memory_type=VIP_BUFFER_MEMORY_TYPE_DEFAULT;
  vip_query_input(net,0,VIP_BUFFER_PROP_DATA_FORMAT,&p.data_format); vip_query_input(net,0,VIP_BUFFER_PROP_NUM_OF_DIMENSION,&p.num_of_dims);
  vip_query_input(net,0,VIP_BUFFER_PROP_SIZES_OF_DIMENSION,p.sizes); vip_query_input(net,0,VIP_BUFFER_PROP_QUANT_FORMAT,&p.quant_format);
  vip_query_input(net,0,VIP_BUFFER_PROP_FIXED_POINT_POS,&p.quant_data.dfp.fixed_point_pos);
  vip_buffer in; vip_status_e ib=vip_create_buffer(&p,sizeof(p),&in); fprintf(stderr,"inbuf=%d dims=%d sizes=%d,%d,%d,%d fmt=%d q=%d\n",ib,p.num_of_dims,p.sizes[0],p.sizes[1],p.sizes[2],p.sizes[3],p.data_format,p.quant_format); if(ib!=VIP_SUCCESS) return 1;
  vip_buffer out; memset(&p,0,sizeof(p)); p.memory_type=VIP_BUFFER_MEMORY_TYPE_DEFAULT;
  vip_query_output(net,0,VIP_BUFFER_PROP_DATA_FORMAT,&p.data_format); vip_query_output(net,0,VIP_BUFFER_PROP_NUM_OF_DIMENSION,&p.num_of_dims);
  vip_query_output(net,0,VIP_BUFFER_PROP_SIZES_OF_DIMENSION,p.sizes); vip_query_output(net,0,VIP_BUFFER_PROP_QUANT_FORMAT,&p.quant_format);
  vip_query_output(net,0,VIP_BUFFER_PROP_FIXED_POINT_POS,&p.quant_data.dfp.fixed_point_pos);
  if(vip_create_buffer(&p,sizeof(p),&out)!=VIP_SUCCESS){fprintf(stderr,"out buffer failed\n");return 1;}
  fprintf(stderr,"prepare=%d\n",vip_prepare_network(net)); fprintf(stderr,"setin=%d setout=%d\n",vip_set_input(net,0,in),vip_set_output(net,0,out));
  int n=argc-2; double tot=0;
  for(int i=0;i<n;i++){
    FILE*f=fopen(argv[2+i],"rb"); if(!f){fprintf(stderr,"open %s failed\n",argv[2+i]);return 1;}
    unsigned char buf[64*64]; if(fread(buf,1,sizeof(buf),f)!=sizeof(buf)){fprintf(stderr,"short frame\n");return 1;} fclose(f);
    int16_t *q=(int16_t*)vip_map_buffer(in); for(int k=0;k<64*64;k++){int v=((int)buf[k]*32768+127)/255; if(v>32767)v=32767; q[k]=(int16_t)v;} vip_unmap_buffer(in);
    double t=now(); vip_status_e st=vip_run_network(net); double dt=now()-t; tot+=dt;
    int16_t *o=(int16_t*)vip_map_buffer(out); long sum=0; for(int k=0;k<4*64*64;k++) sum+=o[k]; const char*op=getenv("NPU_OUT"); if(op&&i==0){FILE*g=fopen(op,"wb");fwrite(o,2,4*64*64,g);fclose(g);} const char*od=getenv("NPU_OUTDIR"); if(od){char path[512];snprintf(path,sizeof(path),"%s/f%03d.bin",od,i);FILE*g=fopen(path,"wb");if(g){fwrite(o,2,4*64*64,g);fclose(g);}} vip_unmap_buffer(out);
    printf("frame %d %.3f ms status %d sum %ld\n",i,dt*1e3,st,sum);
  }
  printf("frames %d total %.3f ms avg %.3f ms\n",n,tot*1e3,tot*1e3/n);
  vip_destroy_buffer(in); vip_destroy_buffer(out); vip_destroy_network(net); vip_destroy();
  return 0;
}
