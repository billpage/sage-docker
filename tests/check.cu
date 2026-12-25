// CUDA C check: N independent RK4 trajectories, compared with the same code on the CPU.
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <chrono>
#include <cuda_runtime.h>
template<class T> __host__ __device__ T f(T x){ return -sin(x)*exp(T(-0.1)*x*x); }
template<class T> __host__ __device__ T traj(int i, int steps){
    T x=T(0.1)+T(1e-6)*i, p=T(0.3), h=T(0.01);
    for(int k=0;k<steps;k++){
        T a1=f(x),b1=p, a2=f(x+T(.5)*h*b1),b2=p+T(.5)*h*a1, a3=f(x+T(.5)*h*b2),b3=p+T(.5)*h*a2, a4=f(x+h*b3),b4=p+h*a3;
        x+=h*(b1+2*b2+2*b3+b4)/6; p+=h*(a1+2*a2+2*a3+a4)/6;
    }
    return x;
}
template<class T> __global__ void kern(T*out,int n,int steps){
    int i=blockIdx.x*blockDim.x+threadIdx.x; if(i<n) out[i]=traj<T>(i,steps);
}
#define CK(e) do{ cudaError_t r=(e); if(r!=cudaSuccess){ printf("CUDA error: %s\n",cudaGetErrorString(r)); exit(1);} }while(0)
template<class T> void run(const char*name,int n,int steps,double tol){
    T*d; T*h=(T*)malloc(n*sizeof(T));
    CK(cudaMalloc(&d,n*sizeof(T)));
    kern<T><<<(n+255)/256,256>>>(d,n,steps); CK(cudaDeviceSynchronize());      // warm-up
    auto t0=std::chrono::steady_clock::now();
    kern<T><<<(n+255)/256,256>>>(d,n,steps); CK(cudaDeviceSynchronize());
    double tg=std::chrono::duration<double>(std::chrono::steady_clock::now()-t0).count();
    CK(cudaMemcpy(h,d,n*sizeof(T),cudaMemcpyDeviceToHost));
    int m=20000; double err=0; t0=std::chrono::steady_clock::now();
    for(int i=0;i<m;i++) err=fmax(err,fabs((double)h[i]-(double)traj<T>(i,steps)));
    double tc=std::chrono::duration<double>(std::chrono::steady_clock::now()-t0).count()*n/m;
    printf("%-7s GPU %.4f s, one CPU core %.2f s (scaled), ratio %.1f, max |GPU-CPU| %.1e %s\n",
           name,tg,tc,tc/tg,err,err<tol?"ok":"FAIL");
    CK(cudaFree(d)); free(h); if(err>=tol) exit(1);
}
int main(){
    cudaDeviceProp p; CK(cudaGetDeviceProperties(&p,0));
    printf("%s, compute capability %d.%d, %.1f GiB\n",p.name,p.major,p.minor,p.totalGlobalMem/1073741824.0);
    run<float>("float",1<<20,1000,1e-3); run<double>("double",1<<20,1000,1e-11);
}
