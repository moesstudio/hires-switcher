use crate::models::{AppPreferences, SwitchHistoryItem};
use serde::{Deserialize, Serialize};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

const MAX_HISTORY_ITEMS: usize = 200;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PersistedState {
    pub preferences: AppPreferences,
    pub history: Vec<SwitchHistoryItem>,
}

/// Crash-safe atomic JSON store for preferences and switch audit history.
pub struct StateStore {
    path: PathBuf,
    state: PersistedState,
}

impl StateStore {
    pub fn open(path: impl AsRef<Path>) -> io::Result<Self> {
        let path = path.as_ref().to_path_buf();
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let state = if path.exists() {
            let bytes = fs::read(&path)?;
            serde_json::from_slice(&bytes).unwrap_or_default()
        } else {
            PersistedState::default()
        };
        Ok(Self { path, state })
    }

    pub fn in_memory_temp(path: impl AsRef<Path>) -> io::Result<Self> {
        Self::open(path)
    }

    pub fn preferences(&self) -> &AppPreferences {
        &self.state.preferences
    }

    pub fn set_preferences(&mut self, prefs: AppPreferences) -> io::Result<()> {
        self.state.preferences = prefs;
        self.persist()
    }

    pub fn history(&self) -> &[SwitchHistoryItem] {
        &self.state.history
    }

    pub fn push_history(&mut self, item: SwitchHistoryItem) -> io::Result<()> {
        self.state.history.insert(0, item);
        if self.state.history.len() > MAX_HISTORY_ITEMS {
            self.state.history.truncate(MAX_HISTORY_ITEMS);
        }
        self.persist()
    }

    fn persist(&self) -> io::Result<()> {
        let tmp_path = self.path.with_extension("json.tmp");
        let serialized = serde_json::to_vec_pretty(&self.state)
            .map_err(|err| io::Error::new(io::ErrorKind::InvalidData, err))?;
        fs::write(&tmp_path, serialized)?;
        fs::rename(&tmp_path, &self.path)?;
        Ok(())
    }
}
