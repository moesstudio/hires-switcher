#![cfg(windows)]

use std::env;
use windows::core::HSTRING;
use windows::Win32::Foundation::ERROR_SUCCESS;
use windows::Win32::System::Registry::{
    RegCloseKey, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW, HKEY,
    HKEY_CURRENT_USER, KEY_READ, KEY_WRITE, REG_SZ,
};

const RUN_SUBKEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
const VALUE_NAME: &str = "HiResSwitcher";

pub fn is_startup_enabled() -> bool {
    unsafe {
        let subkey = HSTRING::from(RUN_SUBKEY);
        let mut hkey = HKEY::default();
        if RegOpenKeyExW(HKEY_CURRENT_USER, &subkey, Some(0), KEY_READ, &mut hkey) != ERROR_SUCCESS {
            return false;
        }
        let val_name = HSTRING::from(VALUE_NAME);
        let status = RegQueryValueExW(hkey, &val_name, None, None, None, None);
        let _ = RegCloseKey(hkey);
        status == ERROR_SUCCESS
    }
}

pub fn set_startup_enabled(enable: bool) -> Result<(), String> {
    unsafe {
        let subkey = HSTRING::from(RUN_SUBKEY);
        let mut hkey = HKEY::default();
        let open_res = RegOpenKeyExW(HKEY_CURRENT_USER, &subkey, Some(0), KEY_WRITE, &mut hkey);
        if open_res != ERROR_SUCCESS {
            return Err(format!("Failed opening Windows Run registry key: {open_res:?}"));
        }

        let val_name = HSTRING::from(VALUE_NAME);
        let result = if enable {
            let exe = env::current_exe()
                .map_err(|err| format!("Failed getting executable path: {err}"))?;
            let command = format!("\"{}\" --tray", exe.display());
            let mut wide: Vec<u16> = command.encode_utf16().chain(std::iter::once(0)).collect();
            let bytes = std::slice::from_raw_parts(
                wide.as_mut_ptr() as *const u8,
                wide.len() * std::mem::size_of::<u16>(),
            );
            let set_res = RegSetValueExW(hkey, &val_name, Some(0), REG_SZ, Some(bytes));
            if set_res == ERROR_SUCCESS {
                Ok(())
            } else {
                Err(format!("RegSetValueExW failed: {set_res:?}"))
            }
        } else {
            let del_res = RegDeleteValueW(hkey, &val_name);
            if del_res == ERROR_SUCCESS {
                Ok(())
            } else {
                Ok(())
            }
        };

        let _ = RegCloseKey(hkey);
        result
    }
}
