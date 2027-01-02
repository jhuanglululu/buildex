//! WorldEdit CUI sends a version on join. Each reply is one raw UTF-8 payload.

use simc::prelude::*;
use simc::proto::packets::play::serverbound::CustomPayload;
use simc::proto::{Channel, channel::REGISTER, codec::Rest};

use crate::edit::{Selection, volume};

const CUI: Channel<Vec<u8>, Rest> = Channel::new("worldedit:cui");

pub fn register(conn: &mut Conn<Play>) -> Result<(), ConnError> {
    let channel = Ident::from_static(CUI.id()).expect("valid CUI channel");
    REGISTER.send(&vec![channel], conn)
}

#[derive(Default)]
pub struct Link {
    active: bool,
    sent: Option<Selection>,
}

impl Link {
    pub fn read(&mut self, packet: &CustomPayload) -> bool {
        if packet.channel.as_str() != CUI.id() {
            return false;
        }
        if let Some(version) = packet.data.strip_prefix(b"v|")
            && !version.is_empty()
            && version.iter().all(u8::is_ascii_digit)
            && version.iter().any(|&digit| digit != b'0')
        {
            self.active = true;
            self.entered_world();
        }
        true
    }

    pub fn entered_world(&mut self) {
        self.sent = None;
    }

    /// Returns whether the client draws the selection itself.
    pub fn show(&mut self, selection: Selection, conn: &mut Conn<Play>) -> Result<bool, ConnError> {
        if !self.active {
            return Ok(false);
        }
        if self.sent != Some(selection) {
            // Starting a cuboid also removes any corners that are no longer selected.
            CUI.send(&b"s|cuboid".to_vec(), conn)?;
            let size = selection.bounds().map_or(0, volume);
            for (i, corner) in selection.corners.iter().enumerate() {
                if let Some(BlockPos { x, y, z }) = corner {
                    let point = format!("p|{i}|{x}|{y}|{z}|{size}");
                    CUI.send(&point.into_bytes(), conn)?;
                }
            }
            self.sent = Some(selection);
        }
        Ok(true)
    }
}
