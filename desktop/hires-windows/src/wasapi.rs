#![cfg(windows)]

use hires_core_rs::coordinator::{ApplyResult, AudioBackend};
use hires_core_rs::models::{AudioOutputDevice, SupportedFormat, TransportType};
use std::collections::BTreeSet;
use std::ffi::c_void;
use std::mem::size_of;
use windows::core::{GUID, HRESULT, HSTRING, Interface, PCWSTR, PWSTR};
use windows::Win32::Devices::FunctionDiscovery::PKEY_Device_FriendlyName;
use windows::Win32::Foundation::{RPC_E_CHANGED_MODE, S_OK};
use windows::Win32::Media::Audio::{
    eConsole, eRender, AUDCLNT_SHAREMODE_SHARED, DEVICE_STATE_ACTIVE, IAudioClient, IMMDevice,
    IMMDeviceEnumerator, MMDeviceEnumerator, PKEY_AudioEngine_DeviceFormat, WAVEFORMATEX,
    WAVEFORMATEXTENSIBLE,
};
use windows::Win32::Media::KernelStreaming::{
    KSDATAFORMAT_SUBTYPE_PCM, WAVE_FORMAT_EXTENSIBLE,
};
use windows::Win32::Media::Multimedia::KSDATAFORMAT_SUBTYPE_IEEE_FLOAT;
use windows::Win32::System::Com::StructuredStorage::PropVariantClear;
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_ALL, COINIT_MULTITHREADED, STGM_READ,
};
use windows::Win32::System::Variant::VT_BLOB;

const PROBE_RATES_HZ: &[u32] = &[
    44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 768_000,
];
const PROBE_BITS: &[u16] = &[16, 24, 32];

// Undocumented Windows PolicyConfig COM identifiers used for switching WASAPI Shared Mode default formats.
const CLSID_POLICY_CONFIG_CLIENT: GUID = GUID::from_u128(0x870af99c_171d_4f9e_af0d_e63df40c2bc9);
const IID_IPOLICY_CONFIG: GUID = GUID::from_u128(0xf8679f50_850a_41cf_9c72_430f290290c8);

#[repr(C)]
struct IPolicyConfigRawVtbl {
    query_interface: unsafe extern "system" fn(*mut c_void, *const GUID, *mut *mut c_void) -> HRESULT,
    add_ref: unsafe extern "system" fn(*mut c_void) -> u32,
    release: unsafe extern "system" fn(*mut c_void) -> u32,
    get_mix_format: unsafe extern "system" fn(*mut c_void, PCWSTR, *mut *mut WAVEFORMATEX) -> HRESULT,
    get_device_format:
        unsafe extern "system" fn(*mut c_void, PCWSTR, i32, *mut *mut WAVEFORMATEX) -> HRESULT,
    reset_device_format: unsafe extern "system" fn(*mut c_void, PCWSTR) -> HRESULT,
    set_device_format: unsafe extern "system" fn(
        *mut c_void,
        PCWSTR,
        *const WAVEFORMATEX,
        *const WAVEFORMATEX,
    ) -> HRESULT,
}

#[repr(C)]
struct IPolicyConfigRaw {
    vtbl: *const IPolicyConfigRawVtbl,
}

pub struct WasapiBackend;

impl Default for WasapiBackend {
    fn default() -> Self {
        ensure_com_initialized();
        Self
    }
}

fn ensure_com_initialized() {
    unsafe {
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        if hr.is_err() && hr != RPC_E_CHANGED_MODE {
            let _ = hr;
        }
    }
}

impl AudioBackend for WasapiBackend {
    fn list_output_devices(&mut self) -> Result<Vec<AudioOutputDevice>, String> {
        ensure_com_initialized();
        unsafe { enumerate_wasapi_devices() }
    }

    fn apply_format(
        &mut self,
        device_id: &str,
        sample_rate_hz: u32,
        bit_depth: Option<u16>,
    ) -> Result<ApplyResult, String> {
        ensure_com_initialized();
        unsafe { apply_wasapi_device_format(device_id, sample_rate_hz, bit_depth) }
    }
}

unsafe fn enumerate_wasapi_devices() -> Result<Vec<AudioOutputDevice>, String> {
    let enumerator: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
        .map_err(|err| format!("Failed creating IMMDeviceEnumerator: {err}"))?;

    let default_id = enumerator
        .GetDefaultAudioEndpoint(eRender, eConsole)
        .ok()
        .and_then(|dev| read_device_id(&dev));

    let collection = enumerator
        .EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE)
        .map_err(|err| format!("Failed enumerating active audio endpoints: {err}"))?;

    let count = collection
        .GetCount()
        .map_err(|err| format!("Failed getting endpoint count: {err}"))?;

    let mut out = Vec::new();
    for idx in 0..count {
        let Ok(device) = collection.Item(idx) else {
            continue;
        };
        let Some(id) = read_device_id(&device) else {
            continue;
        };
        let name = read_friendly_name(&device).unwrap_or_else(|| id.clone());
        let (current_sample_rate_hz, current_bit_depth) =
            read_current_device_format(&device).unwrap_or((48_000, Some(24)));
        let supported_formats = probe_supported_formats(&device);
        let transport = infer_windows_transport(&name);
        let is_default = default_id.as_deref() == Some(id.as_str());

        out.push(AudioOutputDevice {
            id,
            name,
            transport,
            is_default,
            is_connected: true,
            current_sample_rate_hz,
            current_bit_depth,
            supported_formats,
        });
    }

    Ok(out)
}

unsafe fn apply_wasapi_device_format(
    device_id: &str,
    sample_rate_hz: u32,
    requested_depth: Option<u16>,
) -> Result<ApplyResult, String> {
    let enumerator: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
        .map_err(|err| format!("Failed creating IMMDeviceEnumerator: {err}"))?;
    let wide_id = HSTRING::from(device_id);
    let device = enumerator
        .GetDevice(PCWSTR(wide_id.as_ptr()))
        .map_err(|err| format!("Failed resolving device `{device_id}`: {err}"))?;

    let audio_client: IAudioClient = device
        .Activate(CLSCTX_ALL, None)
        .map_err(|err| format!("Failed activating IAudioClient: {err}"))?;

    let target_depth = requested_depth.unwrap_or(24);
    let chosen_wf = choose_supported_waveformat(&audio_client, sample_rate_hz, target_depth)
        .ok_or_else(|| format!("DAC rejected shared-mode format {} Hz", sample_rate_hz))?;

    set_policy_config_device_format(PCWSTR(wide_id.as_ptr()), &chosen_wf.Format)?;

    let valid_bits = chosen_wf.Samples.wValidBitsPerSample;
    let applied_depth = if valid_bits > 0 {
        Some(valid_bits)
    } else {
        Some(chosen_wf.Format.wBitsPerSample)
    };

    Ok(ApplyResult {
        applied_rate_hz: chosen_wf.Format.nSamplesPerSec,
        applied_bit_depth: applied_depth,
    })
}

unsafe fn set_policy_config_device_format(
    device_id: PCWSTR,
    format: *const WAVEFORMATEX,
) -> Result<(), String> {
    let unknown: windows::core::IUnknown =
        CoCreateInstance(&CLSID_POLICY_CONFIG_CLIENT, None, CLSCTX_ALL)
            .map_err(|err| format!("Failed creating CPolicyConfigClient: {err}"))?;

    let mut raw_policy: *mut c_void = std::ptr::null_mut();
    let qi_hr = unknown.query(&IID_IPOLICY_CONFIG, &mut raw_policy);
    if qi_hr.is_err() || raw_policy.is_null() {
        return Err(format!("IPolicyConfig QueryInterface failed: {qi_hr:?}"));
    }

    let iface = &*(raw_policy as *const IPolicyConfigRaw);
    let set_hr = ((*iface.vtbl).set_device_format)(raw_policy, device_id, format, format);
    ((*iface.vtbl).release)(raw_policy);

    if set_hr.is_ok() {
        Ok(())
    } else {
        Err(format!("IPolicyConfig::SetDeviceFormat failed: {set_hr:?}"))
    }
}

unsafe fn read_device_id(device: &IMMDevice) -> Option<String> {
    let pwstr: PWSTR = device.GetId().ok()?;
    let result = pwstr.to_string().ok();
    CoTaskMemFree(Some(pwstr.0 as *const c_void));
    result
}

unsafe fn read_friendly_name(device: &IMMDevice) -> Option<String> {
    let store = device.OpenPropertyStore(STGM_READ).ok()?;
    let mut prop = store.GetValue(&PKEY_Device_FriendlyName).ok()?;
    let name = prop.Anonymous.Anonymous.Anonymous.pwszVal.to_string().ok();
    let _ = PropVariantClear(&mut prop);
    name
}

unsafe fn read_current_device_format(device: &IMMDevice) -> Option<(u32, Option<u16>)> {
    let store = device.OpenPropertyStore(STGM_READ).ok()?;
    let mut prop = store.GetValue(&PKEY_AudioEngine_DeviceFormat).ok()?;
    let out = if prop.Anonymous.Anonymous.vt == VT_BLOB {
        let blob = prop.Anonymous.Anonymous.Anonymous.blob;
        if blob.cbSize as usize >= size_of::<WAVEFORMATEX>() && !blob.pBlobData.is_null() {
            let wf = &*(blob.pBlobData as *const WAVEFORMATEX);
            let mut bits = wf.wBitsPerSample;
            if wf.wFormatTag as u32 == WAVE_FORMAT_EXTENSIBLE
                && blob.cbSize as usize >= size_of::<WAVEFORMATEXTENSIBLE>()
            {
                let ext = &*(blob.pBlobData as *const WAVEFORMATEXTENSIBLE);
                if ext.Samples.wValidBitsPerSample > 0 {
                    bits = ext.Samples.wValidBitsPerSample;
                }
            }
            Some((wf.nSamplesPerSec, Some(bits)))
        } else {
            None
        }
    } else {
        None
    };
    let _ = PropVariantClear(&mut prop);
    out
}

unsafe fn probe_supported_formats(device: &IMMDevice) -> Vec<SupportedFormat> {
    let Ok(client) = device.Activate::<IAudioClient>(CLSCTX_ALL, None) else {
        return Vec::new();
    };
    let mut found = BTreeSet::<(u32, u16)>::new();
    for &rate in PROBE_RATES_HZ {
        for &bits in PROBE_BITS {
            if choose_supported_waveformat(&client, rate, bits).is_some() {
                found.insert((rate, bits));
            }
        }
    }
    found
        .into_iter()
        .map(|(sample_rate_hz, bit_depth)| SupportedFormat {
            sample_rate_hz,
            bit_depth,
        })
        .collect()
}

unsafe fn choose_supported_waveformat(
    client: &IAudioClient,
    sample_rate_hz: u32,
    preferred_bits: u16,
) -> Option<WAVEFORMATEXTENSIBLE> {
    // USB Audio 2.0 Windows drivers frequently accept 24-bit audio inside a 32-bit padded container,
    // or 32-bit IEEE float / 32-bit PCM / 24-bit packed PCM.
    let candidates: Vec<(u16, u16, GUID)> = match preferred_bits {
        16 => vec![
            (16, 16, KSDATAFORMAT_SUBTYPE_PCM),
            (24, 32, KSDATAFORMAT_SUBTYPE_PCM),
            (32, 32, KSDATAFORMAT_SUBTYPE_PCM),
        ],
        32 => vec![
            (32, 32, KSDATAFORMAT_SUBTYPE_PCM),
            (32, 32, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT),
            (24, 32, KSDATAFORMAT_SUBTYPE_PCM),
            (24, 24, KSDATAFORMAT_SUBTYPE_PCM),
        ],
        _ => vec![
            (24, 24, KSDATAFORMAT_SUBTYPE_PCM),
            (24, 32, KSDATAFORMAT_SUBTYPE_PCM),
            (32, 32, KSDATAFORMAT_SUBTYPE_PCM),
            (32, 32, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT),
            (16, 16, KSDATAFORMAT_SUBTYPE_PCM),
        ],
    };

    for (valid_bits, container_bits, subformat) in candidates {
        let wf = build_waveformat_extensible(sample_rate_hz, valid_bits, container_bits, subformat);
        let mut closest: *mut WAVEFORMATEX = std::ptr::null_mut();
        let hr = client.IsFormatSupported(
            AUDCLNT_SHAREMODE_SHARED,
            &wf.Format,
            Some(&mut closest),
        );
        if !closest.is_null() {
            CoTaskMemFree(Some(closest as *const c_void));
        }
        if hr == S_OK {
            return Some(wf);
        }
    }
    None
}

fn build_waveformat_extensible(
    sample_rate_hz: u32,
    valid_bits: u16,
    container_bits: u16,
    subformat: GUID,
) -> WAVEFORMATEXTENSIBLE {
    let channels: u16 = 2;
    let block_align = channels * (container_bits / 8);
    let avg_bytes_per_sec = sample_rate_hz * u32::from(block_align);

    let mut wf = WAVEFORMATEXTENSIBLE::default();
    wf.Format = WAVEFORMATEX {
        wFormatTag: WAVE_FORMAT_EXTENSIBLE as u16,
        nChannels: channels,
        nSamplesPerSec: sample_rate_hz,
        nAvgBytesPerSec: avg_bytes_per_sec,
        nBlockAlign: block_align,
        wBitsPerSample: container_bits,
        cbSize: (size_of::<WAVEFORMATEXTENSIBLE>() - size_of::<WAVEFORMATEX>()) as u16,
    };
    wf.Samples.wValidBitsPerSample = valid_bits;
    wf.dwChannelMask = 0x3; // KSAUDIO_SPEAKER_STEREO
    wf.SubFormat = subformat;
    wf
}

fn infer_windows_transport(name: &str) -> TransportType {
    let lower = name.to_ascii_lowercase();
    if lower.contains("usb")
        || lower.contains("dac")
        || lower.contains("cayin")
        || lower.contains("fiio")
        || lower.contains("chord")
        || lower.contains("topping")
        || lower.contains("ifc")
    {
        TransportType::Usb
    } else if lower.contains("bluetooth") || lower.contains("hands-free") || lower.contains("airpods") {
        TransportType::Bluetooth
    } else if lower.contains("hdmi") || lower.contains("nvidia") || lower.contains("displayport") {
        TransportType::HdmiDisplayPort
    } else if lower.contains("realtek") || lower.contains("speakers") {
        TransportType::BuiltIn
    } else {
        TransportType::Unknown
    }
}
