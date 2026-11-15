use std::fs::File;
use std::io::Read;
use std::path::Path;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProbedAudioFormat {
    pub sample_rate_hz: u32,
    pub bit_depth: Option<u16>,
}

/// Inspects native FLAC, WAV, or AIFF/AIFC file headers without external C dependencies.
pub fn inspect_audio_file(path: &Path) -> Option<ProbedAudioFormat> {
    let mut file = File::open(path).ok()?;
    let mut header = [0u8; 4096];
    let n = file.read(&mut header).ok()?;
    inspect_audio_bytes(&header[..n])
}

/// Parses sample rate & bit depth directly from an initial audio file byte slice.
pub fn inspect_audio_bytes(data: &[u8]) -> Option<ProbedAudioFormat> {
    if data.starts_with(b"fLaC") {
        return parse_flac_streaminfo(data);
    }
    if data.len() >= 12 && &data[0..4] == b"RIFF" && &data[8..12] == b"WAVE" {
        return parse_wav_fmt(data);
    }
    if data.len() >= 12 && &data[0..4] == b"FORM" && (&data[8..12] == b"AIFF" || &data[8..12] == b"AIFC") {
        return parse_aiff_comm(data);
    }
    None
}

fn parse_flac_streaminfo(data: &[u8]) -> Option<ProbedAudioFormat> {
    if data.len() < 42 {
        return None;
    }
    let block_type = data[4] & 0x7F;
    if block_type != 0 {
        return None;
    }
    let block_len = u32::from_be_bytes([0, data[5], data[6], data[7]]) as usize;
    if block_len < 34 || data.len() < 8 + 18 {
        return None;
    }
    // STREAMINFO bytes 10..14 (offset 8 + 10 = 18):
    // 20 bits sample rate, 3 bits (channels - 1), 5 bits (bits_per_sample - 1)
    let raw = u32::from_be_bytes([data[18], data[19], data[20], data[21]]);
    let sample_rate_hz = raw >> 12;
    let bps = (((raw >> 4) & 0x1F) + 1) as u16;
    if sample_rate_hz == 0 {
        return None;
    }
    Some(ProbedAudioFormat {
        sample_rate_hz,
        bit_depth: if (4..=32).contains(&bps) { Some(bps) } else { None },
    })
}

fn parse_wav_fmt(data: &[u8]) -> Option<ProbedAudioFormat> {
    let mut pos = 12usize;
    while pos + 8 <= data.len() {
        let chunk_id = &data[pos..pos + 4];
        let chunk_size = u32::from_le_bytes([data[pos + 4], data[pos + 5], data[pos + 6], data[pos + 7]]) as usize;
        let payload_start = pos + 8;
        if chunk_id == b"fmt " && payload_start + 16 <= data.len() {
            let sample_rate_hz = u32::from_le_bytes([
                data[payload_start + 4],
                data[payload_start + 5],
                data[payload_start + 6],
                data[payload_start + 7],
            ]);
            let bps = u16::from_le_bytes([data[payload_start + 14], data[payload_start + 15]]);
            if sample_rate_hz > 0 {
                return Some(ProbedAudioFormat {
                    sample_rate_hz,
                    bit_depth: if bps > 0 { Some(bps) } else { None },
                });
            }
            return None;
        }
        let padded = chunk_size + (chunk_size % 2);
        pos = payload_start.checked_add(padded)?;
    }
    None
}

fn parse_aiff_comm(data: &[u8]) -> Option<ProbedAudioFormat> {
    let mut pos = 12usize;
    while pos + 8 <= data.len() {
        let chunk_id = &data[pos..pos + 4];
        let chunk_size = u32::from_be_bytes([data[pos + 4], data[pos + 5], data[pos + 6], data[pos + 7]]) as usize;
        let payload_start = pos + 8;
        if chunk_id == b"COMM" && payload_start + 18 <= data.len() {
            let bps = u16::from_be_bytes([data[payload_start + 6], data[payload_start + 7]]);
            let sample_rate_hz = decode_ieee754_extended80(&data[payload_start + 8..payload_start + 18])?;
            if sample_rate_hz > 0 {
                return Some(ProbedAudioFormat {
                    sample_rate_hz,
                    bit_depth: if bps > 0 { Some(bps) } else { None },
                });
            }
            return None;
        }
        let padded = chunk_size + (chunk_size % 2);
        pos = payload_start.checked_add(padded)?;
    }
    None
}

fn decode_ieee754_extended80(bytes: &[u8]) -> Option<u32> {
    if bytes.len() != 10 {
        return None;
    }
    let exp_sign = u16::from_be_bytes([bytes[0], bytes[1]]);
    if (exp_sign & 0x8000) != 0 {
        return None;
    }
    let exponent = (exp_sign & 0x7FFF) as i32 - 16383;
    let mantissa = u64::from_be_bytes([
        bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9],
    ]);
    if exponent < 0 || exponent >= 31 {
        return None;
    }
    let val = (mantissa as f64) * 2.0_f64.powi(exponent - 63);
    let rounded = val.round();
    if rounded.is_finite() && rounded > 0.0 {
        Some(rounded as u32)
    } else {
        None
    }
}
