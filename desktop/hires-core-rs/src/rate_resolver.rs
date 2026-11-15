use crate::models::{AudioOutputDevice, ResolutionStrategy, ResolvedAudioTarget};
use std::collections::BTreeSet;

const FAMILY_44100: &[u32] = &[44_100, 88_200, 176_400, 352_800, 705_600];
const FAMILY_48000: &[u32] = &[48_000, 96_000, 192_000, 384_000, 768_000];

/// Deterministic sample-rate and bit-depth resolver respecting 44.1 kHz vs 48 kHz clock families
/// and optional maximum ceiling caps.
pub fn resolve_target(
    requested_rate_hz: u32,
    requested_bit_depth: Option<u16>,
    device: &AudioOutputDevice,
    prefer_multiples: bool,
    bit_depth_switching_enabled: bool,
    max_sample_rate_hz: Option<u32>,
) -> ResolvedAudioTarget {
    let all_rates: Vec<u32> = device
        .supported_formats
        .iter()
        .map(|f| f.sample_rate_hz)
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();

    if all_rates.is_empty() {
        return ResolvedAudioTarget {
            sample_rate_hz: requested_rate_hz,
            bit_depth: None,
            strategy: ResolutionStrategy::Unchanged,
        };
    }

    let supported_rates: Vec<u32> = match max_sample_rate_hz {
        Some(cap) if cap > 0 => {
            let capped: Vec<u32> = all_rates.iter().copied().filter(|&r| r <= cap).collect();
            if capped.is_empty() {
                vec![all_rates[0]]
            } else {
                capped
            }
        }
        _ => all_rates,
    };

    let (resolved_rate, strategy) = resolve_rate(requested_rate_hz, &supported_rates, prefer_multiples);

    let resolved_depth = if bit_depth_switching_enabled {
        requested_bit_depth.and_then(|target_depth| {
            let matching_depths: Vec<u16> = device
                .supported_formats
                .iter()
                .filter(|f| f.sample_rate_hz == resolved_rate)
                .map(|f| f.bit_depth)
                .collect();
            if matching_depths.contains(&target_depth) {
                Some(target_depth)
            } else {
                matching_depths
                    .into_iter()
                    .filter(|&d| d >= target_depth)
                    .min()
            }
        })
    } else {
        None
    };

    ResolvedAudioTarget {
        sample_rate_hz: resolved_rate,
        bit_depth: resolved_depth,
        strategy,
    }
}

fn resolve_rate(requested: u32, supported: &[u32], prefer_multiples: bool) -> (u32, ResolutionStrategy) {
    if supported.contains(&requested) {
        return (requested, ResolutionStrategy::Exact);
    }

    if prefer_multiples {
        if let Some(multiple) = best_integer_multiple(requested, supported) {
            return (multiple, ResolutionStrategy::IntegerMultiple);
        }
    }

    if let Some(&higher) = supported.iter().find(|&&r| r > requested) {
        return (higher, ResolutionStrategy::NearestHigher);
    }

    let nearest = supported
        .iter()
        .copied()
        .min_by_key(|&r| r.abs_diff(requested))
        .unwrap_or(requested);
    (nearest, ResolutionStrategy::NearestAvailable)
}

fn best_integer_multiple(requested: u32, supported: &[u32]) -> Option<u32> {
    let same_family: Vec<u32> = supported
        .iter()
        .copied()
        .filter(|&candidate| same_clock_family(requested, candidate))
        .collect();
    if same_family.is_empty() {
        return None;
    }

    if let Some(highest_divisor) = same_family
        .iter()
        .copied()
        .filter(|&r| r < requested && requested % r == 0)
        .max()
    {
        return Some(highest_divisor);
    }

    same_family
        .into_iter()
        .filter(|&r| r > requested && r % requested == 0)
        .min()
}

pub fn same_clock_family(lhs: u32, rhs: u32) -> bool {
    (FAMILY_44100.contains(&lhs) && FAMILY_44100.contains(&rhs))
        || (FAMILY_48000.contains(&lhs) && FAMILY_48000.contains(&rhs))
        || lhs == rhs
}
