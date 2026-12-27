use crate::journal::Event;
use anyhow::Result;
use zbus::{
    Message,
    blocking::{Connection, Proxy},
};

const NAME: &str = "com.github.shermp.nickeldbus";
const PATH: &str = "/nickeldbus";

pub fn proxy(conn: &Connection) -> Result<Proxy<'_>> {
    Ok(Proxy::new(conn, NAME, PATH, NAME)?)
}

// The proxy filters sender, path and interface. Only retain reading diagnostics.
pub fn decode(msg: &Message) -> Result<Option<Event>> {
    let header = msg.header();
    Ok(match header.member().map(|m| m.as_str()) {
        Some("rvPageChanged") => Some(Event::Page {
            page: msg.body().deserialize::<i32>()?,
        }),
        Some("ndbViewChanged") => Some(Event::View {
            view: msg.body().deserialize::<String>()?,
        }),
        Some("pfmAboutToConnect") => Some(Event::Usb),
        _ => None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wire_signatures() -> Result<()> {
        let page = Message::signal(PATH, NAME, "rvPageChanged")?.build(&42i32)?;
        assert_eq!(decode(&page)?, Some(Event::Page { page: 42 }));
        let view = Message::signal(PATH, NAME, "ndbViewChanged")?.build(&"ReadingView")?;
        assert_eq!(
            decode(&view)?,
            Some(Event::View {
                view: "ReadingView".into()
            })
        );
        let usb = Message::signal(PATH, NAME, "pfmAboutToConnect")?.build(&())?;
        assert_eq!(decode(&usb)?, Some(Event::Usb));
        let other = Message::signal(PATH, NAME, "unrelated")?.build(&"private")?;
        assert_eq!(decode(&other)?, None);
        let invalid = Message::signal(PATH, NAME, "rvPageChanged")?.build(&"42")?;
        assert!(decode(&invalid).is_err());
        Ok(())
    }
}
