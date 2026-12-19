use crate::{analysis::entry, document::path};
use clust_frontend::{modules::load_buffers, parser::parse_application};
use std::{collections::BTreeMap, path::PathBuf};

// Validate the complete proposed source snapshot before returning edits.
pub fn checked(buffers: &BTreeMap<PathBuf, String>, uri: &str) -> Result<(), &'static str> {
    let file = path(uri).ok_or("Save the file before renaming")?;
    let root = entry(&file).map_err(|_| "Cannot resolve project entry")?;
    let loaded = load_buffers(&root, buffers, parse_application);
    let module = loaded
        .module
        .ok_or("Rename would leave an invalid module")?;
    clust_core::check::check_clust(&module)
        .map_err(|_| "Rename would leave unresolved names or change a checked contract")?;
    Ok(())
}
