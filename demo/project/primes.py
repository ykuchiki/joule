"""Counts the primes below N with a plain sieve. Run: python3 primes.py"""
import time

N = 6_000_000
start = time.time()
sieve = bytearray([1]) * N
sieve[0] = sieve[1] = 0
for i in range(2, int(N ** 0.5) + 1):
    if sieve[i]:
        sieve[i * i::i] = bytearray(len(range(i * i, N, i)))
print(f"{sum(sieve)} primes below {N:,} in {time.time() - start:.2f} s")
