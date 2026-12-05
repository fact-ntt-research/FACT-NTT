import json
import math
from pathlib import Path

def is_prime(n: int) -> bool:
    if n < 2:
        return False
    if n % 2 == 0:
        return n == 2
    r = int(math.isqrt(n))
    for d in range(3, r + 1, 2):
        if n % d == 0:
            return False
    return True

def prime_factors(n: int):
    factors = set()
    d = 2
    while d * d <= n:
        while n % d == 0:
            factors.add(d)
            n //= d
        d += 1
    if n > 1:
        factors.add(n)
    return sorted(factors)

def smallest_primitive_root(p: int) -> int:
    phi = p - 1
    pf = prime_factors(phi)
    for g in range(2, p):
        if all(pow(g, phi // q, p) != 1 for q in pf):
            return g
    raise RuntimeError(f"No primitive root for {p}")

def order_mod(a: int, p: int) -> int:
    # check order divides p-1
    phi = p - 1
    ord_val = phi
    for q in prime_factors(phi):
        while ord_val % q == 0 and pow(a, ord_val // q, p) == 1:
            ord_val //= q
    return ord_val

def analyze_prime(p: int, n_order: int = 1024):
    prim = is_prime(p)
    div_ok = ((p - 1) % n_order == 0)
    res = {
        "p": p,
        "bit_length": p.bit_length(),
        "is_prime": prim,
        "p_minus_1_div_1024": div_ok,
        "signed_max_abs": (p - 1) // 2,
    }
    if prim and div_ok:
        g = smallest_primitive_root(p)
        psi = pow(g, (p - 1) // n_order, p)
        res["primitive_root_g"] = g
        res["psi_order_1024"] = psi
        res["psi_actual_order"] = order_mod(psi, p)
        res["psi_pow_512_mod_p"] = pow(psi, 512, p)  # should be p - 1
        res["psi_pow_1024_mod_p"] = pow(psi, 1024, p)  # should be 1
    return res

def main():
    # Dynamic range bounds for N=1024 (R=512, Nh=511, Cin=4)
    int4_max_abs = 4 * 511 * (8 * 8)          # 130,816
    int4_min_mod = 2 * int4_max_abs + 1       # 261,633
    int8_max_abs = 4 * 511 * (128 * 128)      # 33,488,896
    int8_min_mod = 2 * int8_max_abs + 1       # 66,977,793

    # Check smallest integer > int4_min_mod with (p-1) % 1024 == 0
    k_start = (int4_min_mod - 1 + 1023) // 1024
    smallest_int4_cand = k_start * 1024 + 1
    smallest_int4_prime = smallest_int4_cand
    while not is_prime(smallest_int4_prime):
        smallest_int4_prime += 1024

    # All 26-bit primes > int8_min_mod with (p-1) % 1024 == 0
    k8_start = (int8_min_mod - 1 + 1023) // 1024
    primes_26b = []
    p = k8_start * 1024 + 1
    while p < (1 << 26):
        if is_prime(p):
            primes_26b.append(p)
        p += 1024

    # Named primes discussed in R5.Q2
    named = [12289, 13313, 40961, 65537, 114689, 163841, 254977, 520193, smallest_int4_prime]
    named_unique = sorted(set(named))
    named_results = [analyze_prime(x, 1024) for x in named_unique]
    primes_26b_results = [analyze_prime(x, 1024) for x in primes_26b]

    p1, p2 = 520193, 254977
    pair_14b = (12289, 13313)

    out = {
        "bounds_n1024_cin4_nh511": {
            "int4_max_abs": int4_max_abs,
            "int4_min_mod_exclusive": 2 * int4_max_abs,
            "int4_smallest_1mod1024_int": smallest_int4_cand,
            "int4_smallest_1mod1024_prime": smallest_int4_prime,
            "int4_smallest_prime_bits": smallest_int4_prime.bit_length(),
            "int8_max_abs": int8_max_abs,
            "int8_min_mod_exclusive": 2 * int8_max_abs,
            "p1_p2_product": p1 * p2,
            "p1_p2_signed_max_abs": (p1 * p2 - 1) // 2,
            "pair_14b_product": pair_14b[0] * pair_14b[1],
            "pair_14b_signed_max_abs": (pair_14b[0] * pair_14b[1] - 1) // 2,
            "pair_14b_covers_int8_n1024_cin4": (pair_14b[0] * pair_14b[1] > 2 * int8_max_abs),
        },
        "named_primes": named_results,
        "valid_26bit_primes_for_int8_n1024_cin4": {
            "count": len(primes_26b_results),
            "first": primes_26b_results[0] if primes_26b_results else None,
            "last": primes_26b_results[-1] if primes_26b_results else None,
            "all": primes_26b_results,
        },
    }

    out_path = Path(r"<local_workspace>")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(out, indent=2), encoding="utf-8")
    print(json.dumps({
        "int4_smallest_1mod1024_int": smallest_int4_cand,
        "int4_smallest_1mod1024_prime": smallest_int4_prime,
        "int4_smallest_prime_bits": smallest_int4_prime.bit_length(),
        "valid_26bit_primes_count": len(primes_26b_results),
        "valid_26bit_first": primes_26b[0] if primes_26b else None,
        "valid_26bit_last": primes_26b[-1] if primes_26b else None,
        "pair_14b_covers_int8": pair_14b[0] * pair_14b[1] > 2 * int8_max_abs,
    }, indent=2))

if __name__ == "__main__":
    main()
