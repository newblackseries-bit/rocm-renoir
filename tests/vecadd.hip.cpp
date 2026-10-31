// Probe L2: print gcnArchName + vector add 1M floats, compare vs CPU
#include <hip/hip_runtime.h>
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <vector>

__global__ void vecadd(const float* a, const float* b, float* c, int n) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n) c[i] = a[i] + b[i];
}

int main() {
    hipDeviceProp_t prop;
    hipError_t e = hipGetDeviceProperties(&prop, 0);
    if (e != hipSuccess) { printf("hipGetDeviceProperties FAILED: %s\n", hipGetErrorString(e)); return 2; }
    printf("device0: %s gcnArchName=%s\n", prop.name, prop.gcnArchName);
    const int N = 1 << 20;
    std::vector<float> ha(N), hb(N), hc(N);
    for (int i = 0; i < N; i++) { ha[i] = (i % 97) * 0.5f; hb[i] = (i % 89) * 0.25f; }
    float *da, *db, *dc;
    if (hipMalloc(&da, N * sizeof(float)) != hipSuccess) { printf("hipMalloc FAILED\n"); return 3; }
    hipMalloc(&db, N * sizeof(float));
    hipMalloc(&dc, N * sizeof(float));
    hipMemcpy(da, ha.data(), N * sizeof(float), hipMemcpyHostToDevice);
    hipMemcpy(db, hb.data(), N * sizeof(float), hipMemcpyHostToDevice);
    vecadd<<<(N + 255) / 256, 256>>>(da, db, dc, N);
    e = hipDeviceSynchronize();
    if (e != hipSuccess) { printf("KERNEL/SYNC FAILED: %s\n", hipGetErrorString(e)); return 4; }
    hipMemcpy(hc.data(), dc, N * sizeof(float), hipMemcpyDeviceToHost);
    double maxerr = 0;
    for (int i = 0; i < N; i++) {
        double ref = (double)ha[i] + (double)hb[i];
        double d = fabs((double)hc[i] - ref);
        if (d > maxerr) maxerr = d;
    }
    printf("maxerr=%g %s\n", maxerr, maxerr < 1e-3 ? "PASS" : "FAIL");
    return maxerr < 1e-3 ? 0 : 5;
}
