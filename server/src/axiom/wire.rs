//! What Axiom's packets hold: numbers are big-endian, and a block or section position is one long.

use simc::data::{BlockPos, BlockState, SectionPos};
use simc::nbt::{Compound, Limits, read_disk, write_disk};
use simc::proto::codec::{Codec, VarInt};
use simc::world::{BlockContainer, BlockLayout, Encoding, Layout, PalettedContainer};
use uuid::Uuid;
use zstd::bulk::{Compressor, Decompressor};

/// The position that ends a list of positions. No world reaches there.
pub const END: i64 = pack(-33_554_432, -2_048, -33_554_432);
/// The state in a buffer where it changes nothing.
pub const KEEP: BlockState = BlockState::VOID_AIR;
const LAST_STATE: u16 = BlockState::COUNT - 1;
/// The bits of an entry that is a state's own id.
const DIRECT_BITS: u8 = (u16::BITS - LAST_STATE.leading_zeros()) as u8;
/// The most bytes of the data of all blocks in a packet, unpacked. A sign has some 200.
const MOST_DATA: usize = 8 << 20;
/// How deep the data of a block may nest.
const DATA_DEPTH: u32 = 64;
/// What Axiom packs the data of blocks with, from AxiomPaper (see `LICENSE-AxiomPaper`).
const DICTIONARY: &[u8] = include_bytes!("block_entities_v1.dict");

pub type Parsed<T> = Result<T, String>;

const fn pack(x: i32, y: i32, z: i32) -> i64 {
    (x as i64) << 38 | (z as i64 & 0x3FF_FFFF) << 12 | (y as i64 & 0xFFF)
}

fn unpack(packed: i64) -> [i32; 3] {
    [packed >> 38, packed << 52 >> 52, packed << 26 >> 38].map(|side| side as i32)
}

/// Unpacks the data of the blocks in one packet.
pub struct Unpacker {
    zstd: Decompressor<'static>,
    /// How many bytes it may still make.
    left: usize,
}

impl Unpacker {
    pub fn new() -> Parsed<Unpacker> {
        let zstd = Decompressor::with_dictionary(DICTIONARY);
        Ok(Unpacker {
            zstd: zstd.map_err(|error| error.to_string())?,
            left: MOST_DATA,
        })
    }
}

pub struct Reader<'a>(pub &'a [u8]);

impl<'a> Reader<'a> {
    pub fn bytes(&mut self, len: usize) -> Parsed<&'a [u8]> {
        let (head, tail) = (self.0.split_at_checked(len)).ok_or("it ends too early")?;
        self.0 = tail;
        Ok(head)
    }

    fn array<const N: usize>(&mut self) -> Parsed<[u8; N]> {
        Ok(self.bytes(N)?.try_into().expect("it has this length"))
    }

    pub fn u8(&mut self) -> Parsed<u8> {
        Ok(self.array::<1>()?[0])
    }

    pub fn bool(&mut self) -> Parsed<bool> {
        Ok(self.u8()? != 0)
    }

    pub fn i32(&mut self) -> Parsed<i32> {
        self.array().map(i32::from_be_bytes)
    }

    pub fn i64(&mut self) -> Parsed<i64> {
        self.array().map(i64::from_be_bytes)
    }

    pub fn f32(&mut self) -> Parsed<f32> {
        self.array().map(f32::from_be_bytes)
    }

    pub fn f64(&mut self) -> Parsed<f64> {
        self.array().map(f64::from_be_bytes)
    }

    pub fn uuid(&mut self) -> Parsed<Uuid> {
        self.array().map(Uuid::from_bytes)
    }

    pub fn varint(&mut self) -> Parsed<i32> {
        VarInt::decode(&mut self.0).map_err(|error| error.to_string())
    }

    /// The length of a list whose entries take `size` bytes or more each.
    pub fn len(&mut self, size: usize) -> Parsed<usize> {
        let len = self.varint()?;
        (usize::try_from(len).ok())
            .filter(|len| len.saturating_mul(size) <= self.0.len())
            .ok_or_else(|| format!("a list can't have {len} entries"))
    }

    pub fn string(&mut self) -> Parsed<&'a str> {
        let len = self.len(1)?;
        std::str::from_utf8(self.bytes(len)?).map_err(|error| error.to_string())
    }

    pub fn block_pos(&mut self) -> Parsed<BlockPos> {
        let [x, y, z] = unpack(self.i64()?);
        Ok(BlockPos::new(x, y, z))
    }

    /// A section's position, or `None` at the end of the list.
    pub fn section_pos(&mut self) -> Parsed<Option<SectionPos>> {
        let packed = self.i64()?;
        let [x, y, z] = unpack(packed);
        Ok((packed != END).then(|| SectionPos::new(x, y, z)))
    }

    pub fn state(&mut self) -> Parsed<BlockState> {
        let id = self.varint()?;
        state(i64::from(id))
    }

    /// The states of a section, as a chunk has them.
    pub fn states(&mut self) -> Parsed<BlockContainer<BlockState>> {
        let bits = match self.u8()? {
            0 => return Ok(PalettedContainer::new(self.state()?)),
            bits @ 1..=4 => bits.max(4),
            bits @ 5..=8 => bits,
            _ => DIRECT_BITS,
        };
        let palette: Option<Vec<BlockState>> = if bits <= 8 {
            let len = self.len(1)?;
            Some((0..len).map(|_| self.state()).collect::<Parsed<_>>()?)
        } else {
            None
        };
        let each = 64 / usize::from(bits);
        let words = self.bytes(BlockLayout::ENTRIES.div_ceil(each) * 8)?;
        let entries = words.as_chunks::<8>().0.iter().flat_map(|word| {
            let word = u64::from_be_bytes(*word);
            (0..each).map(move |at| word >> (at * usize::from(bits)) & ((1 << bits) - 1))
        });
        let mut used: Vec<BlockState> = Vec::new();
        // The slot in `used` of an entry, by the entry.
        let mut slots: Vec<Option<u16>> = vec![None; 1 << bits];
        let mut indices = Vec::with_capacity(BlockLayout::ENTRIES);
        for entry in entries.take(BlockLayout::ENTRIES) {
            let entry = entry as usize;
            let slot = match slots[entry] {
                Some(slot) => slot,
                None => {
                    let state = match &palette {
                        Some(palette) => *palette.get(entry).ok_or("a block isn't listed")?,
                        None => state(entry as i64)?,
                    };
                    used.push(state);
                    *slots[entry].insert(used.len() as u16 - 1)
                }
            };
            indices.push(slot);
        }
        let bits = usize::from(BlockLayout::bits_for(used.len()));
        let words: Vec<u64> = match bits {
            0 => Vec::new(),
            bits => (indices.chunks(64 / bits))
                .map(|word| {
                    let entries = word.iter().enumerate();
                    entries.fold(0, |word, (at, slot)| word | u64::from(*slot) << (at * bits))
                })
                .collect(),
        };
        PalettedContainer::from_packed(used, words).map_err(|error| error.to_string())
    }

    /// The data of a block, packed by itself.
    pub fn data(&mut self, unpacker: &mut Unpacker) -> Parsed<Compound> {
        let size = usize::try_from(self.varint()?).unwrap_or(usize::MAX);
        let dictionary = self.u8()?;
        let len = self.len(1)?;
        let packed = self.bytes(len)?;
        if dictionary != 0 {
            return Err("a block's data is packed in an unknown way".to_owned());
        }
        let left = unpacker.left.checked_sub(size);
        unpacker.left = left.ok_or("the data of its blocks is too large")?;
        let unpacked =
            (unpacker.zstd.decompress(packed, size)).map_err(|error| error.to_string())?;
        let limits = Limits {
            max_depth: DATA_DEPTH,
            ..Limits::NETWORK
        };
        read_disk(&mut &unpacked[..], limits).map_err(|error| error.to_string())
    }
}

fn state(id: i64) -> Parsed<BlockState> {
    let state = u16::try_from(id).ok().and_then(BlockState::from_id);
    state.ok_or_else(|| format!("there is no block state {id}"))
}

/// Packs the data of blocks.
pub fn packer() -> Parsed<Compressor<'static>> {
    Compressor::with_dictionary(zstd::DEFAULT_COMPRESSION_LEVEL, DICTIONARY)
        .map_err(|error| error.to_string())
}

#[derive(Clone, Default)]
pub struct Writer(pub Vec<u8>);

impl Writer {
    pub fn u8(&mut self, value: u8) -> &mut Writer {
        self.0.push(value);
        self
    }

    pub fn bool(&mut self, value: bool) -> &mut Writer {
        self.u8(value.into())
    }

    pub fn i32(&mut self, value: i32) -> &mut Writer {
        self.0.extend(value.to_be_bytes());
        self
    }

    pub fn i64(&mut self, value: i64) -> &mut Writer {
        self.0.extend(value.to_be_bytes());
        self
    }

    pub fn varint(&mut self, value: i32) -> &mut Writer {
        VarInt::encode(&value, &mut self.0).expect("every number has a form");
        self
    }

    pub fn string(&mut self, value: &str) -> &mut Writer {
        self.varint(value.len() as i32);
        self.0.extend(value.as_bytes());
        self
    }

    pub fn strings(&mut self, values: &[&str]) -> &mut Writer {
        self.varint(values.len() as i32);
        for value in values {
            self.string(value);
        }
        self
    }

    pub fn block_pos(&mut self, at: BlockPos) -> &mut Writer {
        self.i64(pack(at.x, at.y, at.z))
    }

    pub fn section_pos(&mut self, at: SectionPos) -> &mut Writer {
        self.i64(pack(at.x, at.y, at.z))
    }

    /// The states of a section, as a chunk has them.
    pub fn states<T>(
        &mut self,
        blocks: &BlockContainer<T>,
        state: impl Fn(&T) -> BlockState,
    ) -> &mut Writer {
        let id = |block: &T| i32::from(state(block).id());
        match blocks.encoding() {
            Encoding::Single => return self.u8(0).varint(id(&blocks.palette()[0])),
            Encoding::Indirect => {
                self.u8(blocks.bits_per_entry());
                self.varint(blocks.palette().len() as i32);
                for block in blocks.palette() {
                    self.varint(id(block));
                }
                for word in blocks.packed() {
                    self.i64(word.cast_signed());
                }
            }
            Encoding::Direct => {
                self.u8(DIRECT_BITS);
                let bits = usize::from(DIRECT_BITS);
                let ids: Vec<u64> = blocks.iter().map(|block| id(block) as u64).collect();
                for word in ids.chunks(64 / bits) {
                    let entries = word.iter().enumerate();
                    let word = entries.fold(0, |word, (at, id)| word | id << (at * bits));
                    self.i64(word.cast_signed());
                }
            }
        }
        self
    }

    /// The data of a block, packed by itself.
    pub fn data(&mut self, data: &Compound, packer: &mut Compressor) -> Parsed<()> {
        let mut unpacked = Vec::new();
        write_disk(data, &mut unpacked).map_err(|error| error.to_string())?;
        let packed = packer
            .compress(&unpacked)
            .map_err(|error| error.to_string())?;
        self.varint(unpacked.len() as i32)
            .u8(0)
            .varint(packed.len() as i32);
        self.0.extend(packed);
        Ok(())
    }
}
