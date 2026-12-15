// Domain shared by the Axum service and the offline replay control.
use serde::{Deserialize, Serialize};

#[derive(Serialize)]
pub struct Todo {
    id: usize,
    title: String,
    done: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Title {
    title: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Done {
    done: bool,
}

pub(crate) fn title(body: &[u8]) -> Option<String> {
    let value = serde_json::from_slice::<Title>(body).ok()?.title;
    if value.is_empty() || serde_json::to_vec(&value).ok()?.len() > 126 {
        return None;
    }
    Some(value)
}

#[derive(Default)]
pub struct Store(Vec<Option<Todo>>);

impl Store {
    pub fn create(&mut self, body: &[u8]) -> Result<&Todo, u16> {
        if self.0.len() == 4096 {
            return Err(409);
        }
        let title = title(body).ok_or(400u16)?;
        let id = self.0.len() + 1;
        self.0.push(Some(Todo {
            id,
            title,
            done: false,
        }));
        Ok(self.0[id - 1].as_ref().unwrap())
    }

    pub fn list(&self) -> Vec<&Todo> {
        self.0.iter().flatten().collect()
    }

    pub fn item(&mut self, id: usize, method: &str, body: &[u8]) -> Result<Option<&Todo>, u16> {
        let slot = self.0.get_mut(id.wrapping_sub(1)).ok_or(404u16)?;
        if slot.is_none() {
            return Err(404);
        }
        if method == "DELETE" {
            *slot = None;
            return Ok(None);
        }
        let todo = slot.as_mut().unwrap();
        if method == "PATCH" {
            if let Some(text) = title(body) {
                todo.title = text;
            } else if let Ok(update) = serde_json::from_slice::<Done>(body) {
                todo.done = update.done;
            } else {
                return Err(400);
            }
        }
        Ok(Some(todo))
    }
}
