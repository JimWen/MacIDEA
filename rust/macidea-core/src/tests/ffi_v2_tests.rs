use std::mem::{align_of, offset_of, size_of};
use std::path::PathBuf;

use serde_json::Value;

use crate::editor::doc_handle::{
    status, DocHandleRegistry, V2DiffHunk, V2FoldRegion, MAX_DOC_HANDLE_BYTES, MAX_OPEN_DOC_HANDLES,
};
use crate::editor::line_edit::{line_edit, LineEditOperation, LineEditRequest};
use crate::runtime::ffi_v2::{
    macidea_core_v2_abi_info, macidea_core_v2_doc_apply_edits, macidea_core_v2_doc_close,
    macidea_core_v2_doc_diff_against_base, macidea_core_v2_doc_fold_regions,
    macidea_core_v2_doc_line_edit, macidea_core_v2_doc_open, macidea_core_v2_free_bytes,
    macidea_core_v2_free_error, macidea_core_v2_stateless_diff,
    macidea_core_v2_stateless_line_edit, MacIdeaV2AbiInfo, MacIdeaV2ByteSlice, MacIdeaV2Error,
    MacIdeaV2LineEditResult, MacIdeaV2OwnedBytes, MacIdeaV2TextEdit,
};

fn slice(s: &str) -> MacIdeaV2ByteSlice {
    MacIdeaV2ByteSlice {
        ptr: if s.is_empty() {
            std::ptr::null()
        } else {
            s.as_ptr()
        },
        len: s.len(),
    }
}

fn read_owned_utf8(buf: MacIdeaV2OwnedBytes) -> String {
    if buf.ptr.is_null() || buf.len == 0 {
        return String::new();
    }
    let bytes = unsafe { std::slice::from_raw_parts(buf.ptr, buf.len) };
    String::from_utf8(bytes.to_vec()).expect("valid utf8")
}

#[test]
fn abi_v2_struct_layouts_match_shared_fixture() {
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let fixture_path = manifest_dir
        .join("../../shared/fixtures/ffi/abi-v2-layout.json")
        .canonicalize()
        .expect("abi-v2-layout.json exists");
    let raw = std::fs::read_to_string(&fixture_path).expect("read layout fixture");
    let json: Value = serde_json::from_str(&raw).expect("parse layout fixture");
    let structs = json["structs"].as_object().expect("structs object");

    let check = |name: &str, size: usize, align: usize, offsets: &[(&str, usize)]| {
        let entry = structs
            .get(name)
            .unwrap_or_else(|| panic!("missing {name}"));
        assert_eq!(
            entry["size"].as_u64().unwrap() as usize,
            size,
            "{name} size"
        );
        assert_eq!(
            entry["align"].as_u64().unwrap() as usize,
            align,
            "{name} align"
        );
        let off_map = entry["offsets"].as_object().unwrap();
        assert_eq!(off_map.len(), offsets.len(), "{name} offset count");
        for &(field, expected_off) in offsets {
            assert_eq!(
                off_map[field].as_u64().unwrap() as usize,
                expected_off,
                "{name}.{field} offset"
            );
        }
    };

    check(
        "MacIdeaV2AbiInfo",
        size_of::<MacIdeaV2AbiInfo>(),
        align_of::<MacIdeaV2AbiInfo>(),
        &[
            ("abi_major", offset_of!(MacIdeaV2AbiInfo, abi_major)),
            ("abi_minor", offset_of!(MacIdeaV2AbiInfo, abi_minor)),
            (
                "capability_flags",
                offset_of!(MacIdeaV2AbiInfo, capability_flags),
            ),
            (
                "max_open_handles",
                offset_of!(MacIdeaV2AbiInfo, max_open_handles),
            ),
            ("reserved", offset_of!(MacIdeaV2AbiInfo, reserved)),
        ],
    );
    check(
        "MacIdeaV2ByteSlice",
        size_of::<MacIdeaV2ByteSlice>(),
        align_of::<MacIdeaV2ByteSlice>(),
        &[
            ("ptr", offset_of!(MacIdeaV2ByteSlice, ptr)),
            ("len", offset_of!(MacIdeaV2ByteSlice, len)),
        ],
    );
    check(
        "MacIdeaV2OwnedBytes",
        size_of::<MacIdeaV2OwnedBytes>(),
        align_of::<MacIdeaV2OwnedBytes>(),
        &[
            ("ptr", offset_of!(MacIdeaV2OwnedBytes, ptr)),
            ("len", offset_of!(MacIdeaV2OwnedBytes, len)),
            ("cap", offset_of!(MacIdeaV2OwnedBytes, cap)),
        ],
    );
    check(
        "MacIdeaV2Error",
        size_of::<MacIdeaV2Error>(),
        align_of::<MacIdeaV2Error>(),
        &[
            ("status", offset_of!(MacIdeaV2Error, status)),
            ("reserved", offset_of!(MacIdeaV2Error, reserved)),
            ("message", offset_of!(MacIdeaV2Error, message)),
        ],
    );
    check(
        "MacIdeaV2TextEdit",
        size_of::<MacIdeaV2TextEdit>(),
        align_of::<MacIdeaV2TextEdit>(),
        &[
            ("start_utf16", offset_of!(MacIdeaV2TextEdit, start_utf16)),
            ("end_utf16", offset_of!(MacIdeaV2TextEdit, end_utf16)),
            ("utf8_text", offset_of!(MacIdeaV2TextEdit, utf8_text)),
        ],
    );
    check(
        "MacIdeaV2LineEditResult",
        size_of::<MacIdeaV2LineEditResult>(),
        align_of::<MacIdeaV2LineEditResult>(),
        &[
            ("flags", offset_of!(MacIdeaV2LineEditResult, flags)),
            ("reserved", offset_of!(MacIdeaV2LineEditResult, reserved)),
            (
                "replaced_start_utf16",
                offset_of!(MacIdeaV2LineEditResult, replaced_start_utf16),
            ),
            (
                "replaced_len_utf16",
                offset_of!(MacIdeaV2LineEditResult, replaced_len_utf16),
            ),
            (
                "selection_start_utf16",
                offset_of!(MacIdeaV2LineEditResult, selection_start_utf16),
            ),
            (
                "selection_len_utf16",
                offset_of!(MacIdeaV2LineEditResult, selection_len_utf16),
            ),
            (
                "replacement_utf8",
                offset_of!(MacIdeaV2LineEditResult, replacement_utf8),
            ),
        ],
    );
    check(
        "MacIdeaV2FoldRegion",
        size_of::<V2FoldRegion>(),
        align_of::<V2FoldRegion>(),
        &[
            ("start_line", offset_of!(V2FoldRegion, start_line)),
            ("end_line", offset_of!(V2FoldRegion, end_line)),
            ("kind", offset_of!(V2FoldRegion, kind)),
            ("flags", offset_of!(V2FoldRegion, flags)),
            ("reserved", offset_of!(V2FoldRegion, reserved)),
        ],
    );
    check(
        "MacIdeaV2DiffHunk",
        size_of::<V2DiffHunk>(),
        align_of::<V2DiffHunk>(),
        &[
            ("old_start_line", offset_of!(V2DiffHunk, old_start_line)),
            ("old_line_count", offset_of!(V2DiffHunk, old_line_count)),
            ("new_start_line", offset_of!(V2DiffHunk, new_start_line)),
            ("new_line_count", offset_of!(V2DiffHunk, new_line_count)),
            ("text_byte_offset", offset_of!(V2DiffHunk, text_byte_offset)),
            ("text_byte_len", offset_of!(V2DiffHunk, text_byte_len)),
        ],
    );
}

#[test]
fn abi_info_reports_v2_capabilities_and_handle_limit() {
    let info = macidea_core_v2_abi_info();
    assert_eq!(info.abi_major, 2);
    assert_eq!(info.abi_minor, 0);
    assert_eq!(info.capability_flags, 0b111);
    assert_eq!(info.max_open_handles, MAX_OPEN_DOC_HANDLES as u32);
    assert_eq!(info.reserved, 0);
}

#[test]
fn doc_line_edit_matches_full_document_line_edit_across_all_operations_and_encodings() {
    let samples = [
        "line0\nline1\nline2\nline3\nline4\n",
        "line0\nline1\nline2\nline3\nline4",
        "alpha\r\nbeta\r\ngamma\r\ndelta\r\n",
        "emoji 😀 line0\n中文 line1\nrocket 🚀 line2\nend",
        "single line only",
    ];
    let ops = [
        (0u32, LineEditOperation::ToggleLineComment, Some("//")),
        (1, LineEditOperation::DuplicateLine, None),
        (2, LineEditOperation::DeleteLine, None),
        (3, LineEditOperation::MoveLineUp, None),
        (4, LineEditOperation::MoveLineDown, None),
        (5, LineEditOperation::CopyLineUp, None),
        (6, LineEditOperation::CopyLineDown, None),
    ];

    for source in samples {
        let mut handle = 0u64;
        let mut rev = 0u64;
        let mut err = MacIdeaV2Error {
            status: 0,
            reserved: 0,
            message: MacIdeaV2OwnedBytes {
                ptr: std::ptr::null_mut(),
                len: 0,
                cap: 0,
            },
        };
        let open_rc = unsafe {
            macidea_core_v2_doc_open(
                slice(source),
                slice("sample.go"),
                &mut handle,
                &mut rev,
                &mut err,
            )
        };
        assert_eq!(open_rc, status::OK);

        let utf16_len = source.encode_utf16().count();
        let probe_offsets = [0usize, 2.min(utf16_len), utf16_len / 2, utf16_len];

        for &(op_code, op_enum, token) in &ops {
            for &offset in &probe_offsets {
                // Skip offsets inside surrogate pairs for clean probe coordinates.
                let prefix_valid = source
                    .char_indices()
                    .scan(0usize, |acc, (_, ch)| {
                        let start = *acc;
                        *acc += ch.len_utf16();
                        Some(start)
                    })
                    .any(|start| start == offset)
                    || offset == utf16_len;
                if !prefix_valid {
                    continue;
                }

                let expected = line_edit(LineEditRequest {
                    operation: op_enum,
                    source: source.to_string(),
                    selection_start: offset,
                    selection_length: 0,
                    comment_token: token.map(str::to_string),
                })
                .expect("reference line_edit");

                let mut res = MacIdeaV2LineEditResult {
                    flags: 0,
                    reserved: 0,
                    replaced_start_utf16: 0,
                    replaced_len_utf16: 0,
                    selection_start_utf16: 0,
                    selection_len_utf16: 0,
                    replacement_utf8: MacIdeaV2OwnedBytes {
                        ptr: std::ptr::null_mut(),
                        len: 0,
                        cap: 0,
                    },
                };
                let rc = unsafe {
                    macidea_core_v2_doc_line_edit(
                        handle,
                        rev,
                        op_code,
                        offset as u64,
                        0,
                        slice(token.unwrap_or("")),
                        &mut res,
                        &mut err,
                    )
                };
                assert_eq!(rc, status::OK);
                let applied = (res.flags & 1) != 0;
                assert_eq!(
                    applied, expected.applied,
                    "applied mismatch op={op_code} offset={offset} src={source:?}"
                );
                if applied {
                    assert_eq!(
                        res.replaced_start_utf16 as usize,
                        expected.replaced_start.unwrap()
                    );
                    assert_eq!(
                        res.replaced_len_utf16 as usize,
                        expected.replaced_length.unwrap()
                    );
                    assert_eq!(
                        res.selection_start_utf16 as usize,
                        expected.selection_start.unwrap()
                    );
                    assert_eq!(
                        res.selection_len_utf16 as usize,
                        expected.selection_length.unwrap()
                    );
                    assert_eq!(
                        read_owned_utf8(res.replacement_utf8),
                        expected.text.as_deref().unwrap()
                    );
                }
                unsafe { macidea_core_v2_free_bytes(res.replacement_utf8) };

                // Also verify stateless v2 binary matches identically.
                let mut stateless_res = MacIdeaV2LineEditResult {
                    flags: 0,
                    reserved: 0,
                    replaced_start_utf16: 0,
                    replaced_len_utf16: 0,
                    selection_start_utf16: 0,
                    selection_len_utf16: 0,
                    replacement_utf8: MacIdeaV2OwnedBytes {
                        ptr: std::ptr::null_mut(),
                        len: 0,
                        cap: 0,
                    },
                };
                let stateless_rc = unsafe {
                    macidea_core_v2_stateless_line_edit(
                        slice(source),
                        op_code,
                        offset as u64,
                        0,
                        slice(token.unwrap_or("")),
                        &mut stateless_res,
                        &mut err,
                    )
                };
                assert_eq!(stateless_rc, status::OK);
                let stateless_applied = (stateless_res.flags & 1) != 0;
                assert_eq!(
                    stateless_applied, expected.applied,
                    "stateless applied mismatch op={op_code} offset={offset} src={source:?}"
                );
                if stateless_applied {
                    assert_eq!(
                        stateless_res.replaced_start_utf16 as usize,
                        expected.replaced_start.unwrap()
                    );
                    assert_eq!(
                        stateless_res.replaced_len_utf16 as usize,
                        expected.replaced_length.unwrap()
                    );
                    assert_eq!(
                        stateless_res.selection_start_utf16 as usize,
                        expected.selection_start.unwrap()
                    );
                    assert_eq!(
                        stateless_res.selection_len_utf16 as usize,
                        expected.selection_length.unwrap()
                    );
                    assert_eq!(
                        read_owned_utf8(stateless_res.replacement_utf8),
                        expected.text.as_deref().unwrap()
                    );
                }
                unsafe { macidea_core_v2_free_bytes(stateless_res.replacement_utf8) };
            }
        }

        assert_eq!(unsafe { macidea_core_v2_doc_close(handle) }, status::OK);
        unsafe { macidea_core_v2_free_error(&mut err) };
    }
}

#[test]
fn doc_handle_enforces_revision_cas_surrogate_safety_fold_cache_and_diff() {
    let base_src = "package main\n\nfunc alpha() {\n\tprintln(\"a\")\n}\n\nfunc beta() {\n\tprintln(\"b\")\n}\n";
    let mut base_handle = 0u64;
    let mut base_rev = 0u64;
    let mut handle = 0u64;
    let mut rev = 0u64;
    let mut err = MacIdeaV2Error {
        status: 0,
        reserved: 0,
        message: MacIdeaV2OwnedBytes {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        },
    };

    unsafe {
        assert_eq!(
            macidea_core_v2_doc_open(
                slice(base_src),
                slice("main.go"),
                &mut base_handle,
                &mut base_rev,
                &mut err
            ),
            status::OK
        );
        assert_eq!(
            macidea_core_v2_doc_open(
                slice(base_src),
                slice("main.go"),
                &mut handle,
                &mut rev,
                &mut err
            ),
            status::OK
        );
    }

    // 1. Fold regions work and honor max_regions truncation flag.
    let mut packed_folds = MacIdeaV2OwnedBytes {
        ptr: std::ptr::null_mut(),
        len: 0,
        cap: 0,
    };
    let mut flags = 0u32;
    unsafe {
        assert_eq!(
            macidea_core_v2_doc_fold_regions(
                handle,
                rev,
                0,
                &mut packed_folds,
                &mut flags,
                &mut err
            ),
            status::OK
        );
        assert_eq!(flags & 2, 0);
        assert_eq!(packed_folds.len % size_of::<V2FoldRegion>(), 0);
        let full_count = packed_folds.len / size_of::<V2FoldRegion>();
        assert!(full_count >= 2);
        macidea_core_v2_free_bytes(packed_folds);

        // Truncated to 1 region sets FLAG_TRUNCATED (bit 1).
        assert_eq!(
            macidea_core_v2_doc_fold_regions(
                handle,
                rev,
                1,
                &mut packed_folds,
                &mut flags,
                &mut err
            ),
            status::OK
        );
        assert_eq!(flags & 2, 2);
        assert_eq!(packed_folds.len, size_of::<V2FoldRegion>());
        macidea_core_v2_free_bytes(packed_folds);
    }

    // 2. Stale revision fails with MACIDEA_V2_ERR_STALE_REVISION.
    let mut new_rev = 0u64;
    let edit_text = "😀";
    let edit = MacIdeaV2TextEdit {
        start_utf16: 0,
        end_utf16: 0,
        utf8_text: slice(edit_text),
    };
    unsafe {
        assert_eq!(
            macidea_core_v2_doc_apply_edits(handle, rev + 99, &edit, 1, &mut new_rev, &mut err),
            status::ERR_STALE_REVISION
        );
        macidea_core_v2_free_error(&mut err);
    }

    // 3. Valid edit advances revision; splitting the inserted emoji surrogate pair fails atomically.
    unsafe {
        assert_eq!(
            macidea_core_v2_doc_apply_edits(handle, rev, &edit, 1, &mut new_rev, &mut err),
            status::OK
        );
        assert_eq!(new_rev, rev + 1);
        rev = new_rev;

        // Offset 1 splits the 2-code-unit UTF-16 surrogate pair "😀".
        let bad_surrogate = MacIdeaV2TextEdit {
            start_utf16: 1,
            end_utf16: 1,
            utf8_text: slice("x"),
        };
        assert_eq!(
            macidea_core_v2_doc_apply_edits(handle, rev, &bad_surrogate, 1, &mut new_rev, &mut err),
            status::ERR_OUT_OF_RANGE
        );
        macidea_core_v2_free_error(&mut err);
    }

    // 4. Diff against base handle produces exact 1 hunk matching stateless diff.
    let mut hunks_buf = MacIdeaV2OwnedBytes {
        ptr: std::ptr::null_mut(),
        len: 0,
        cap: 0,
    };
    let mut blob_buf = MacIdeaV2OwnedBytes {
        ptr: std::ptr::null_mut(),
        len: 0,
        cap: 0,
    };
    unsafe {
        assert_eq!(
            macidea_core_v2_doc_diff_against_base(
                handle,
                base_handle,
                0,
                &mut hunks_buf,
                &mut blob_buf,
                &mut flags,
                &mut err
            ),
            status::OK
        );
        assert_eq!(hunks_buf.len, size_of::<V2DiffHunk>());
        let blob_text = read_owned_utf8(blob_buf);
        assert!(blob_text.contains("-package main\n"));
        assert!(blob_text.contains("+😀package main\n"));
        macidea_core_v2_free_bytes(hunks_buf);
        macidea_core_v2_free_bytes(blob_buf);

        let modified_src = format!("😀{base_src}");
        assert_eq!(
            macidea_core_v2_stateless_diff(
                slice(base_src),
                slice(&modified_src),
                0,
                &mut hunks_buf,
                &mut blob_buf,
                &mut flags,
                &mut err
            ),
            status::OK
        );
        assert_eq!(hunks_buf.len, size_of::<V2DiffHunk>());
        macidea_core_v2_free_bytes(hunks_buf);
        macidea_core_v2_free_bytes(blob_buf);

        assert_eq!(macidea_core_v2_doc_close(handle), status::OK);
        assert_eq!(macidea_core_v2_doc_close(base_handle), status::OK);
        // Double close returns UNKNOWN_HANDLE cleanly.
        assert_eq!(
            macidea_core_v2_doc_close(handle),
            status::ERR_UNKNOWN_HANDLE
        );
    }
}

#[test]
fn doc_handle_enforces_per_document_and_aggregate_byte_budgets() {
    // 1. Verify isolated registry enforces handle count, per-doc limit, and aggregate byte budget
    //    atomically across open, edit growth/shrink, and close.
    let reg = DocHandleRegistry::with_limits(4, 16, 24);
    assert_eq!(reg.total_bytes(), 0);

    // Rejects initial payload at or above per-doc cap (16 bytes).
    let oversized = reg.open_document("0123456789abcdef", "big.txt");
    assert_eq!(oversized.unwrap_err().status, status::ERR_LIMIT_EXCEEDED);
    assert_eq!(reg.total_bytes(), 0);

    let (h1, r1) = reg.open_document("0123456789", "a.txt").expect("open h1");
    let (h2, _r2) = reg.open_document("0123456789", "b.txt").expect("open h2");
    assert_eq!(reg.total_bytes(), 20);

    // Opening a 5-byte third document pushes aggregate 20 + 5 = 25 > 24 and fails cleanly.
    let over_total = reg.open_document("12345", "c.txt");
    assert_eq!(over_total.unwrap_err().status, status::ERR_LIMIT_EXCEEDED);
    assert_eq!(reg.total_bytes(), 20);

    // Growing h1 by 5 bytes fails aggregate budget (25 > 24) without advancing revision.
    let edit_over_total = reg.apply_edits(h1, r1, &[(10, 10, "abcde")]);
    assert_eq!(
        edit_over_total.unwrap_err().status,
        status::ERR_LIMIT_EXCEEDED
    );
    assert_eq!(reg.total_bytes(), 20);

    // Growing h1 to 16 bytes fails per-document limit even if aggregate were large enough.
    let edit_over_doc = reg.apply_edits(h1, r1, &[(10, 10, "abcdef")]);
    assert_eq!(
        edit_over_doc.unwrap_err().status,
        status::ERR_LIMIT_EXCEEDED
    );

    // Shrinking h1 frees aggregate budget so a new handle fits cleanly.
    let r1_next = reg
        .apply_edits(h1, r1, &[(0, 8, "")])
        .expect("shrink h1 to 2 bytes");
    assert_eq!(r1_next, 2);
    assert_eq!(reg.total_bytes(), 12);

    let (h3, _) = reg.open_document("0123456789", "c.txt").expect("open h3");
    assert_eq!(reg.total_bytes(), 22);

    reg.close_document(h1).expect("close h1");
    reg.close_document(h2).expect("close h2");
    reg.close_document(h3).expect("close h3");
    assert_eq!(reg.total_bytes(), 0);

    // 2. Verify public C ABI rejects a real 20 MiB document immediately without allocating a Rope.
    let twenty_mib = "a".repeat(MAX_DOC_HANDLE_BYTES);
    let mut handle = 0u64;
    let mut rev = 0u64;
    let mut err = MacIdeaV2Error {
        status: 0,
        reserved: 0,
        message: MacIdeaV2OwnedBytes {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        },
    };
    unsafe {
        let rc = macidea_core_v2_doc_open(
            slice(&twenty_mib),
            slice("huge.txt"),
            &mut handle,
            &mut rev,
            &mut err,
        );
        assert_eq!(rc, status::ERR_LIMIT_EXCEEDED);
        assert_eq!(handle, 0);
        macidea_core_v2_free_error(&mut err);
    }
}

#[test]
fn chunk_diff_matches_stateless_diff_across_multichunk_and_line_ending_edge_cases() {
    // Build a multi-chunk (~40 KiB) base document spanning dozens of ropey leaf chunks.
    let mut multi_chunk = String::with_capacity(48 * 1024);
    for i in 0..1500 {
        multi_chunk.push_str(&format!("line_{i:04}: const value = {i};\n"));
    }
    let multi_chunk_mid_edit = multi_chunk.replacen(
        "line_0750: const value = 750;\n",
        "line_0750: const value = 999999;\nline_0750_extra: ok;\n",
        1,
    );
    let multi_chunk_start_edit = format!("// banner\n{multi_chunk}");
    let multi_chunk_end_edit = format!("{multi_chunk}// footer\n");

    let cases: Vec<(&str, &str, &str)> = vec![
        ("identical", &multi_chunk, &multi_chunk),
        ("mid_edit", &multi_chunk, &multi_chunk_mid_edit),
        ("start_edit", &multi_chunk, &multi_chunk_start_edit),
        ("end_edit", &multi_chunk, &multi_chunk_end_edit),
        ("crlf_vs_lf_same", "a\r\nb\r\nc\r\n", "a\nb\nc\n"),
        ("crlf_vs_lf_diff", "a\r\nb\r\nc\r\n", "a\nX\nc\n"),
        ("trailing_nl_diff", "a\nb\nc", "a\nb\nc\n"),
        ("empty_to_nonempty", "", "hello\nworld\n"),
        ("nonempty_to_empty", "hello\nworld\n", ""),
        ("partial_suffix_line", "a\nb\n", "xb\n"),
    ];

    for (label, old_src, new_src) in cases {
        let mut base_h = 0u64;
        let mut live_h = 0u64;
        let mut rev = 0u64;
        let mut err = MacIdeaV2Error {
            status: 0,
            reserved: 0,
            message: MacIdeaV2OwnedBytes {
                ptr: std::ptr::null_mut(),
                len: 0,
                cap: 0,
            },
        };
        let mut doc_hunks = MacIdeaV2OwnedBytes {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        };
        let mut doc_blob = MacIdeaV2OwnedBytes {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        };
        let mut doc_flags = 0u32;
        let mut st_hunks = MacIdeaV2OwnedBytes {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        };
        let mut st_blob = MacIdeaV2OwnedBytes {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        };
        let mut st_flags = 0u32;

        unsafe {
            assert_eq!(
                macidea_core_v2_doc_open(
                    slice(old_src),
                    slice("a.go"),
                    &mut base_h,
                    &mut rev,
                    &mut err
                ),
                status::OK
            );
            assert_eq!(
                macidea_core_v2_doc_open(
                    slice(new_src),
                    slice("a.go"),
                    &mut live_h,
                    &mut rev,
                    &mut err
                ),
                status::OK
            );
            assert_eq!(
                macidea_core_v2_doc_diff_against_base(
                    live_h,
                    base_h,
                    0,
                    &mut doc_hunks,
                    &mut doc_blob,
                    &mut doc_flags,
                    &mut err
                ),
                status::OK
            );
            assert_eq!(
                macidea_core_v2_stateless_diff(
                    slice(old_src),
                    slice(new_src),
                    0,
                    &mut st_hunks,
                    &mut st_blob,
                    &mut st_flags,
                    &mut err
                ),
                status::OK
            );

            assert_eq!(doc_flags, st_flags, "flags mismatch for {label}");
            let doc_hunk_bytes = if doc_hunks.len == 0 {
                &[][..]
            } else {
                std::slice::from_raw_parts(doc_hunks.ptr, doc_hunks.len)
            };
            let st_hunk_bytes = if st_hunks.len == 0 {
                &[][..]
            } else {
                std::slice::from_raw_parts(st_hunks.ptr, st_hunks.len)
            };
            assert_eq!(doc_hunk_bytes, st_hunk_bytes, "hunks mismatch for {label}");
            assert_eq!(
                read_owned_utf8(doc_blob),
                read_owned_utf8(st_blob),
                "blob mismatch for {label}"
            );

            macidea_core_v2_free_bytes(doc_hunks);
            macidea_core_v2_free_bytes(doc_blob);
            macidea_core_v2_free_bytes(st_hunks);
            macidea_core_v2_free_bytes(st_blob);
            macidea_core_v2_free_error(&mut err);
            assert_eq!(macidea_core_v2_doc_close(base_h), status::OK);
            assert_eq!(macidea_core_v2_doc_close(live_h), status::OK);
        }
    }
}
