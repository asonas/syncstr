pub(crate) fn migrated_track(library: &str, track: &str) -> Option<String> {
    if [library, track]
        .iter()
        .any(|part| part.len() != 16 || !part.bytes().all(|byte| byte.is_ascii_hexdigit()))
    {
        return None;
    }
    let name = format!(
        "syncstr-migration:{}:{}",
        library.to_ascii_uppercase(),
        track.to_ascii_uppercase()
    );
    let mut bytes = uuid::Uuid::NAMESPACE_URL.as_bytes().to_vec();
    bytes.extend_from_slice(name.as_bytes());
    let digest = sha1(&bytes);
    Some(
        uuid::Builder::from_sha1_bytes(digest[..16].try_into().unwrap())
            .into_uuid()
            .to_string(),
    )
}

// SHA-1 is used only because UUIDv5 names are defined with it, not for security.
fn sha1(input: &[u8]) -> [u8; 20] {
    let mut bytes = input.to_vec();
    bytes.push(0x80);
    while bytes.len() % 64 != 56 {
        bytes.push(0);
    }
    bytes.extend_from_slice(&(input.len() as u64 * 8).to_be_bytes());
    let mut state = [
        0x67452301u32,
        0xefcdab89,
        0x98badcfe,
        0x10325476,
        0xc3d2e1f0,
    ];
    for block in bytes.as_chunks::<64>().0 {
        let mut words = [0u32; 80];
        for (word, bytes) in words.iter_mut().zip(block.as_chunks::<4>().0) {
            *word = u32::from_be_bytes(*bytes);
        }
        for i in 16..80 {
            words[i] = (words[i - 3] ^ words[i - 8] ^ words[i - 14] ^ words[i - 16]).rotate_left(1);
        }
        let [mut a, mut b, mut c, mut d, mut e] = state;
        for (i, word) in words.into_iter().enumerate() {
            let (f, k) = match i {
                0..20 => ((b & c) | (!b & d), 0x5a827999u32),
                20..40 => (b ^ c ^ d, 0x6ed9eba1),
                40..60 => ((b & c) | (b & d) | (c & d), 0x8f1bbcdc),
                _ => (b ^ c ^ d, 0xca62c1d6),
            };
            let next = a
                .rotate_left(5)
                .wrapping_add(f)
                .wrapping_add(e)
                .wrapping_add(k)
                .wrapping_add(word);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = next;
        }
        for (value, next) in state.iter_mut().zip([a, b, c, d, e]) {
            *value = value.wrapping_add(next);
        }
    }
    let mut result = [0; 20];
    for (bytes, word) in result.as_chunks_mut::<4>().0.iter_mut().zip(state) {
        *bytes = word.to_be_bytes();
    }
    result
}

#[cfg(test)]
mod tests {
    #[test]
    fn sha1_vectors() {
        for (input, expected) in [
            (Vec::new(), "da39a3ee5e6b4b0d3255bfef95601890afd80709"),
            (b"abc".to_vec(), "a9993e364706816aba3e25717850c26c9cd0d89d"),
            (vec![b'a'; 55], "c1c8bbdc22796e28c0e15163d20899b65621d65a"),
            (vec![b'a'; 56], "c2db330f6083854c99d4b5bfb6e8f29f201be699"),
            (vec![b'a'; 64], "0098ba824b5c16427bd7a1122a5a442a25ec644d"),
        ] {
            assert_eq!(hex::encode(super::sha1(&input)), expected);
        }
    }

    #[test]
    fn migrated_identity_requires_persistent_ids() {
        for (library, track) in [
            ("0123456789ABCDEF", "FEDCBA9876543210"),
            ("0123456789abcdef", "fedcba9876543210"),
        ] {
            assert_eq!(
                super::migrated_track(library, track).as_deref(),
                Some("45367e57-f31c-57da-9c2a-d91afb7871a4")
            );
        }
        assert_eq!(super::migrated_track("0123456789ABCDEF", "17"), None);
        assert_eq!(super::migrated_track("17", "FEDCBA9876543210"), None);
        assert_eq!(
            super::migrated_track("0123456789ABCDEG", "FEDCBA9876543210"),
            None
        );
    }
}
