// Probe L3: rocblas_sgemm vs CPU reference (column-major, like rocBLAS native layout)
#include <hip/hip_runtime.h>
#include <rocblas/rocblas.h>
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <vector>

int main() {
    hipDeviceProp_t prop;
    if (hipGetDeviceProperties(&prop, 0) != hipSuccess) { printf("hip init FAILED\n"); return 2; }
    printf("device0: %s gcnArchName=%s\n", prop.name, prop.gcnArchName);
    rocblas_handle h;
    rocblas_status st = rocblas_create_handle(&h);
    if (st != rocblas_status_success) { printf("rocblas_create_handle FAILED: %d\n", (int)st); return 3; }
    const int M = 256, N = 256, K = 256;
    std::vector<float> A(M * K), B(K * N), C(M * N, 0.0f);
    for (int i = 0; i < M * K; i++) A[i] = ((i * 7) % 13 - 6) * 0.125f;
    for (int i = 0; i < K * N; i++) B[i] = ((i * 5) % 11 - 5) * 0.0625f;
    float *dA, *dB, *dC;
    hipMalloc(&dA, A.size() * sizeof(float));
    hipMalloc(&dB, B.size() * sizeof(float));
    hipMalloc(&dC, C.size() * sizeof(float));
    hipMemcpy(dA, A.data(), A.size() * sizeof(float), hipMemcpyHostToDevice);
    hipMemcpy(dB, B.data(), B.size() * sizeof(float), hipMemcpyHostToDevice);
    hipMemcpy(dC, C.data(), C.size() * sizeof(float), hipMemcpyHostToDevice);
    const float alpha = 1.0f, beta = 0.0f;
    st = rocblas_sgemm(h, rocblas_operation_none, rocblas_operation_none,
                       M, N, K, &alpha, dA, M, dB, K, &beta, dC, M);
    if (st != rocblas_status_success) { printf("rocblas_sgemm FAILED: %d\n", (int)st); return 4; }
    hipError_t e = hipDeviceSynchronize();
    if (e != hipSuccess) { printf("SYNC FAILED: %s\n", hipGetErrorString(e)); return 5; }
    hipMemcpy(C.data(), dC, C.size() * sizeof(float), hipMemcpyDeviceToHost);
    // CPU reference in the same column-major layout: C[m + n*M] = sum_k A[m + k*M] * B[k + n*K]
    double maxerr = 0;
    for (int n = 0; n < N; n++)
        for (int m = 0; m < M; m++) {
            double s = 0;
            for (int k = 0; k < K; k++) s += (double)A[m + k * M] * (double)B[k + n * K];
            double d = fabs((double)C[m + n * M] - s);
            if (d > maxerr) maxerr = d;
        }
    printf("sgemm maxerr=%g %s\n", maxerr, maxerr < 1e-2 ? "PASS" : "FAIL");
    rocblas_destroy_handle(h);
    return maxerr < 1e-2 ? 0 : 6;
}
