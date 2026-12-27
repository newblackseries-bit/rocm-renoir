// Largest absolute error against the CPU reference, shared by the probes.
// The probe inputs are small multiples of powers of two, so every sum is
// exactly representable in float and the only correct error is 0.
#pragma once
#include <cmath>

struct MaxErr {
    double value = 0;

    // NaN never compares greater than anything, so it has to be kept
    // explicitly. Once stored it stays, because no later value exceeds it.
    void add(double got, double want) {
        double d = std::fabs(got - want);
        if (std::isnan(d) || d > value) value = d;
    }

    bool exact() const { return value == 0; }
};
