//! x86-64 AVX2 fast path for `TileGrid::blend_run` spans.
//!
//! Bit-exact contract with the scalar reference (`blend_run_scalar`):
//! every f32 op mirrors the scalar expression's association order
//! (mul-then-mul, mul-then-add, then div), `divps`/`sqrtps` are IEEE
//! correctly-rounded per element, `+0.5` then round-down reproduces
//! `js_round32`'s floor, and the final `packus`-free dword assembly uses
//! saturating semantics identical to the scalar clamp (`<=0 -> 0`,
//! `>=255 -> 255`). Pixels failing the `a <= 0.001` guard keep their
//! ORIGINAL bytes via the masked blend, exactly like the scalar `continue`.
//! Runtime-detected (relocatable bundle must run on any x86-64); non-AVX2
//! CPUs and non-x86 targets keep the scalar loop untouched. Eraser spans
//! stay on the scalar path (rare, simpler).

use super::SoftRamp;
use std::arch::x86_64::*;
use std::sync::atomic::{AtomicU8, Ordering};

static AVX2_OK: AtomicU8 = AtomicU8::new(u8::MAX); // MAX = unprobed

/// Cached runtime probe.
pub fn have_avx2() -> bool {
    match AVX2_OK.load(Ordering::Relaxed) {
        1 => true,
        0 => false,
        _ => {
            let ok = std::is_x86_feature_detected!("avx2");
            AVX2_OK.store(ok as u8, Ordering::Relaxed);
            ok
        }
    }
}

/// Blend up to 8 consecutive pixels starting at byte offset `o` of tile
/// row buffer `t` (pixel x = `px` … px+7). Returns true if ANY lane wrote.
///
/// # Safety
/// `o + 32 <= t.len()` and the 8 pixels lie inside one tile row;
/// AVX2 support proven by [have_avx2].
#[inline]
#[allow(clippy::too_many_arguments)]
#[target_feature(enable = "avx2")]
pub unsafe fn blend_run8(
    t: &mut [u8],
    o: usize,
    px: i32,
    constant: Option<f32>,
    col_r: u8,
    col_g: u8,
    col_b: u8,
    ramp: &SoftRamp,
) -> bool {
    debug_assert!(o + 32 <= t.len());

    // --- alpha vector (exact SoftRamp::alpha op order) ---------------------
    let offs = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);
    let a = if let Some(c) = constant {
        _mm256_set1_ps(c)
    } else {
        let pxv = _mm256_cvtepi32_ps(_mm256_add_epi32(_mm256_set1_epi32(px), offs));
        // dx = px + 0.5 - xc ; d = sqrt(dx*dx + dy2)
        let dx = _mm256_sub_ps(_mm256_add_ps(pxv, _mm256_set1_ps(0.5)), _mm256_set1_ps(ramp.xc));
        let d = _mm256_sqrt_ps(_mm256_add_ps(_mm256_mul_ps(dx, dx), _mm256_set1_ps(ramp.dy2)));
        let r = _mm256_set1_ps(ramp.r);
        // ca * min((r - d)/rim, 1), 0 where d > r
        let ramp_a = _mm256_mul_ps(
            _mm256_set1_ps(ramp.ca),
            _mm256_min_ps(_mm256_div_ps(_mm256_sub_ps(r, d), _mm256_set1_ps(ramp.rim)), _mm256_set1_ps(1.0)),
        );
        let outside = _mm256_cmp_ps(d, r, _CMP_GT_OQ);
        _mm256_andnot_ps(outside, ramp_a)
    };
    // Guard mirrors the scalar `if a <= 0.001 { continue }`.
    let act = _mm256_castps_si256(_mm256_cmp_ps(a, _mm256_set1_ps(0.001), _CMP_GT_OQ));
    if _mm256_movemask_ps(_mm256_castsi256_ps(act)) == 0 {
        return false;
    }

    // --- destination pixels: gather dwords, extract channel planes ---------
    let idx = _mm256_add_epi32(_mm256_set1_epi32((o / 4) as i32), offs);
    let dst = _mm256_i32gather_epi32::<4>(t.as_ptr() as *const i32, idx);
    let lo_ff = _mm256_set1_epi32(0x0000_00ff);
    let to_f = |v: __m256i| _mm256_cvtepi32_ps(_mm256_and_si256(v, lo_ff));
    let dr = to_f(dst);
    let dg = to_f(_mm256_srli_epi32::<8>(dst));
    let db = to_f(_mm256_srli_epi32::<16>(dst));
    let da = _mm256_div_ps(
        _mm256_cvtepi32_ps(_mm256_and_si256(_mm256_srli_epi32::<24>(dst), lo_ff)),
        _mm256_set1_ps(255.0),
    ); // scalar: t[o+3] as f32 / 255.0 (divps is correctly rounded)

    // --- blend math, mirroring `blend_pixel` op-for-op ---------------------
    let one = _mm256_set1_ps(1.0);
    let one_ma = _mm256_sub_ps(one, a); // (1 - a)
    let na = _mm256_add_ps(a, _mm256_mul_ps(da, one_ma)); // a + da*(1-a)
    let inv = _mm256_blendv_ps(na, one, _mm256_cmp_ps(na, _mm256_setzero_ps(), _CMP_EQ_OQ));
    // js_round32: floor(v + 0.5); all values provably >= 0 here (colors and
    // alphas are non-negative) so the scalar `<=0 -> 0` branch never fires;
    // the >=255 clamp is reproduced by unsigned saturation below.
    let half = _mm256_set1_ps(0.5);
    let rnd = |v: __m256| {
        let r = _mm256_round_ps::<_MM_FROUND_TO_NEG_INF>(_mm256_add_ps(v, half));
        _mm256_cvttps_epi32(r)
    };
    // (col*a + t*da*(1-a)) / inv   [mul t*da, then *(1-a), then add, div]
    let chan = |src: __m256, c: f32| {
        let num = _mm256_add_ps(
            _mm256_mul_ps(_mm256_set1_ps(c), a),
            _mm256_mul_ps(_mm256_mul_ps(src, da), one_ma),
        );
        rnd(_mm256_div_ps(num, inv))
    };
    let rr = chan(dr, col_r as f32);
    let rg = chan(dg, col_g as f32);
    let rb = chan(db, col_b as f32);
    let ra = rnd(_mm256_mul_ps(na, _mm256_set1_ps(255.0)));

    // Pack the four 0..=255 i32 planes into saturated bytes without any
    // cross-lane shuffle: two packus give 16-bit then byte order that WOULD
    // scramble lanes — so instead clamp-and-or in place and store dwords:
    let cl = |v: __m256i| _mm256_min_epi32(_mm256_max_epi32(v, _mm256_setzero_si256()), _mm256_set1_epi32(255));
    let res = _mm256_or_si256(
        _mm256_or_si256(cl(rr), _mm256_slli_epi32::<8>(cl(rg))),
        _mm256_or_si256(_mm256_slli_epi32::<16>(cl(rb)), _mm256_slli_epi32::<24>(cl(ra))),
    );

    // Merge under the per-pixel active mask; inactive lanes keep original
    // bytes verbatim (mirrors the scalar `continue`).
    let orig = _mm256_loadu_si256(t.as_ptr().add(o) as *const __m256i);
    let merged = _mm256_blendv_epi8(orig, res, act);
    _mm256_storeu_si256(t.as_mut_ptr().add(o) as *mut __m256i, merged);
    true
}
