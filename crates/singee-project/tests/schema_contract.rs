//! Validates that `FsTakeRecorder`, `save_project_mix`, and `rename_project` emit manifests
//! conforming strictly to `contracts/schema/project.schema.json`.

use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::Value;
use singee_project::domain::{
    AccompanimentModeKind, NoteEditModeKind, NoteEditRecord, PolishPresetKind, ProjectId,
    ScaleModeKind, VocalPolishSettings,
};
use singee_project::infra::fs::{
    FsTakeRecorder, is_valid_rfc3339_datetime, load_project_bundle, rename_project,
    save_project_mix, save_project_polish, save_project_trim,
};

fn validate_against_schema(manifest: &Value, schema: &Value) {
    let obj = manifest
        .as_object()
        .expect("manifest must be a JSON object");
    let props = schema["properties"]
        .as_object()
        .expect("schema.properties must be an object");

    let required: BTreeSet<&str> = schema["required"]
        .as_array()
        .expect("schema.required must be an array")
        .iter()
        .map(|v| v.as_str().expect("required key must be string"))
        .collect();
    for key in &required {
        assert!(
            obj.contains_key(*key),
            "manifest missing required key '{key}'"
        );
    }

    if schema["additionalProperties"] == Value::Bool(false) {
        for key in obj.keys() {
            assert!(
                props.contains_key(key),
                "manifest contains unexpected key '{key}'"
            );
        }
    }

    assert_eq!(obj["schemaVersion"], props["schemaVersion"]["const"]);

    let pid = obj["projectId"].as_str().expect("projectId must be string");
    let min_len = props["projectId"]["minLength"].as_u64().unwrap() as usize;
    let max_len = props["projectId"]["maxLength"].as_u64().unwrap() as usize;
    assert!((min_len..=max_len).contains(&pid.len()));

    if let Some(display_name) = obj.get("displayName") {
        let dn = display_name.as_str().expect("displayName must be string");
        let dn_min = props["displayName"]["minLength"].as_u64().unwrap() as usize;
        let dn_max = props["displayName"]["maxLength"].as_u64().unwrap() as usize;
        assert!((dn_min..=dn_max).contains(&dn.chars().count()));
    }

    let created_at = obj["createdAt"].as_str().expect("createdAt must be string");
    assert!(
        is_valid_rfc3339_datetime(created_at),
        "createdAt must be a valid RFC 3339 date-time with timezone, got '{created_at}'"
    );

    let allowed_sr = props["sampleRateHz"]["enum"].as_array().unwrap();
    assert!(allowed_sr.contains(&obj["sampleRateHz"]));

    if let Some(mode) = obj.get("accompanimentMode") {
        let allowed_modes = props["accompanimentMode"]["enum"].as_array().unwrap();
        assert!(
            allowed_modes.contains(mode),
            "accompanimentMode {mode} not in schema enum"
        );
    }

    if let Some(offset) = obj.get("alignmentOffsetMs") {
        let val = offset.as_f64().expect("alignmentOffsetMs must be number");
        let min = props["alignmentOffsetMs"]["minimum"].as_f64().unwrap();
        let max = props["alignmentOffsetMs"]["maximum"].as_f64().unwrap();
        assert!((min..=max).contains(&val));
    }

    let tracks = obj["tracks"].as_object().expect("tracks must be object");
    let tracks_props = props["tracks"]["properties"].as_object().unwrap();
    for key in tracks.keys() {
        assert!(tracks_props.contains_key(key), "unexpected tracks.{key}");
    }
    assert_eq!(tracks["vocalRaw"], tracks_props["vocalRaw"]["const"]);
    if let Some(bgm) = tracks.get("bgmRaw") {
        let allowed_bgm = tracks_props["bgmRaw"]["enum"].as_array().unwrap();
        assert!(allowed_bgm.contains(bgm), "unexpected tracks.bgmRaw {bgm}");
    }

    let mix = obj["mix"].as_object().expect("mix must be object");
    let mix_required: BTreeSet<&str> = props["mix"]["required"]
        .as_array()
        .expect("mix.required must be an array")
        .iter()
        .map(|v| v.as_str().expect("mix required key must be string"))
        .collect();
    assert_eq!(mix_required, BTreeSet::from(["vocalGainDb", "bgmGainDb"]));
    let mix_props = props["mix"]["properties"].as_object().unwrap();
    for key in mix.keys() {
        assert!(mix_props.contains_key(key), "unexpected mix.{key}");
    }
    for field in ["vocalGainDb", "bgmGainDb"] {
        let val = mix[field].as_f64().expect("gain must be number");
        let min = mix_props[field]["minimum"].as_f64().unwrap();
        let max = mix_props[field]["maximum"].as_f64().unwrap();
        assert!((min..=max).contains(&val));
    }
    if let Some(ovm) = mix.get("originalVocalMix") {
        let val = ovm.as_f64().expect("originalVocalMix must be number");
        let min = mix_props["originalVocalMix"]["minimum"].as_f64().unwrap();
        let max = mix_props["originalVocalMix"]["maximum"].as_f64().unwrap();
        assert!((min..=max).contains(&val));
    }
    if let Some(clean) = mix.get("useCleanVocal") {
        assert!(clean.is_boolean(), "useCleanVocal must be boolean");
    }
    if let Some(polished) = mix.get("usePolishedVocal") {
        assert!(polished.is_boolean(), "usePolishedVocal must be boolean");
    }
    for field in ["trimStartMs", "trimEndMs"] {
        if let Some(raw) = mix.get(field) {
            let val = raw.as_f64().expect("trim timestamp must be number");
            let min = mix_props[field]["minimum"].as_f64().unwrap();
            let max = mix_props[field]["maximum"].as_f64().unwrap();
            assert!((min..=max).contains(&val));
        }
    }

    if let Some(polish_val) = obj.get("polish") {
        let polish = polish_val.as_object().expect("polish must be object");
        let polish_schema = &props["polish"];
        let polish_required: BTreeSet<&str> = polish_schema["required"]
            .as_array()
            .expect("polish.required must be array")
            .iter()
            .map(|v| v.as_str().expect("polish required key must be string"))
            .collect();
        assert_eq!(
            polish_required,
            BTreeSet::from(["preset", "pitchAmount", "pitchSpeed", "clarity", "reverb"])
        );
        for key in &polish_required {
            assert!(
                polish.contains_key(*key),
                "polish missing required key '{key}'"
            );
        }
        let polish_props = polish_schema["properties"].as_object().unwrap();
        if polish_schema["additionalProperties"] == Value::Bool(false) {
            for key in polish.keys() {
                assert!(polish_props.contains_key(key), "unexpected polish.{key}");
            }
        }
        let allowed_presets = polish_props["preset"]["enum"].as_array().unwrap();
        assert!(allowed_presets.contains(&polish["preset"]));
        if let Some(key_root) = polish.get("keyRoot") {
            let kr = key_root.as_u64().expect("polish.keyRoot must be uint");
            let min = polish_props["keyRoot"]["minimum"].as_u64().unwrap();
            let max = polish_props["keyRoot"]["maximum"].as_u64().unwrap();
            assert!((min..=max).contains(&kr));
        }
        if let Some(scale) = polish.get("scale") {
            let allowed_scales = polish_props["scale"]["enum"].as_array().unwrap();
            assert!(allowed_scales.contains(scale));
        }
        if let Some(key_manual) = polish.get("keyManual") {
            assert!(key_manual.is_boolean(), "polish.keyManual must be boolean");
        }
        for field in ["pitchAmount", "pitchSpeed", "clarity", "reverb"] {
            let val = polish[field]
                .as_f64()
                .expect("polish slider must be number");
            let min = polish_props[field]["minimum"].as_f64().unwrap();
            let max = polish_props[field]["maximum"].as_f64().unwrap();
            assert!((min..=max).contains(&val));
        }
        for field in ["highNoteSupport", "roomClarity"] {
            if let Some(raw) = polish.get(field) {
                let val = raw.as_f64().expect("optional polish slider must be number");
                let min = polish_props[field]["minimum"].as_f64().unwrap();
                let max = polish_props[field]["maximum"].as_f64().unwrap();
                assert!((min..=max).contains(&val));
            }
        }
        if let Some(edits_val) = polish.get("noteEdits") {
            let edits = edits_val
                .as_array()
                .expect("polish.noteEdits must be array");
            let max_items = polish_props["noteEdits"]["maxItems"].as_u64().unwrap() as usize;
            assert!(edits.len() <= max_items);
            let item_schema = &polish_props["noteEdits"]["items"];
            let item_props = item_schema["properties"].as_object().unwrap();
            for item_val in edits {
                let item = item_val.as_object().expect("noteEdit must be object");
                if item_schema["additionalProperties"] == Value::Bool(false) {
                    for key in item.keys() {
                        assert!(item_props.contains_key(key), "unexpected noteEdit.{key}");
                    }
                }
                let _nid = item["noteId"].as_u64().expect("noteId must be uint");
                let semi = item["semitoneOffset"]
                    .as_i64()
                    .expect("semitoneOffset must be int");
                let min = item_props["semitoneOffset"]["minimum"].as_i64().unwrap();
                let max = item_props["semitoneOffset"]["maximum"].as_i64().unwrap();
                assert!((min..=max).contains(&semi));
                let allowed_modes = item_props["mode"]["enum"].as_array().unwrap();
                assert!(allowed_modes.contains(&item["mode"]));
            }
        }
    }
}

fn schema_path() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../contracts/schema/project.schema.json")
}

#[test]
fn recorded_manifests_conform_to_project_schema() {
    let schema: Value =
        serde_json::from_slice(&fs::read(schema_path()).expect("read project.schema.json"))
            .expect("parse project.schema.json");

    let root = std::env::temp_dir().join(format!("singee-schema-contract-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    fs::create_dir_all(&root).unwrap();

    for (name, mode, has_bgm) in [
        ("with_bgm", AccompanimentModeKind::SystemManagedMix, true),
        (
            "vocal_only",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        ),
        ("file_play", AccompanimentModeKind::FilePlayback, true),
        (
            "passthrough",
            AccompanimentModeKind::SystemPassthrough,
            true,
        ),
    ] {
        let id = ProjectId::parse(name).unwrap();
        let rec = FsTakeRecorder::start(&root, &id, "2026-12-18T11:00:00Z", mode, has_bgm).unwrap();
        rec.append_vocal(&[0.0, 0.25, -0.25, 0.0]).unwrap();
        if has_bgm {
            rec.append_bgm(&[0.1, -0.1, 0.2, -0.2]).unwrap();
        }
        rec.finish(-8.5).unwrap();

        let manifest_path = rec.bundle_path().join("project.json");
        let raw = fs::read(&manifest_path).unwrap();
        let manifest: Value = serde_json::from_slice(&raw).unwrap();
        validate_against_schema(&manifest, &schema);
        assert!(manifest.get("displayName").is_none());
        assert!(manifest.get("polish").is_none());
        assert!(manifest["mix"].get("originalVocalMix").is_none());
        assert!(manifest["mix"].get("useCleanVocal").is_none());
        assert!(manifest["mix"].get("usePolishedVocal").is_none());

        save_project_mix(rec.bundle_path(), -2.0, 1.5, 4.25, 1.0, false).unwrap();
        let default_raw = fs::read(&manifest_path).unwrap();
        let default_manifest: Value = serde_json::from_slice(&default_raw).unwrap();
        validate_against_schema(&default_manifest, &schema);
        assert!(default_manifest.get("displayName").is_none());
        assert!(default_manifest["mix"].get("originalVocalMix").is_none());
        assert!(default_manifest["mix"].get("useCleanVocal").is_none());

        save_project_mix(rec.bundle_path(), -2.0, 1.5, 4.25, 0.35, true).unwrap();
        let updated_raw = fs::read(&manifest_path).unwrap();
        let updated: Value = serde_json::from_slice(&updated_raw).unwrap();
        validate_against_schema(&updated, &schema);
        assert_eq!(updated["mix"]["originalVocalMix"].as_f64(), Some(0.35));
        assert_eq!(updated["mix"]["useCleanVocal"].as_bool(), Some(true));

        rename_project(rec.bundle_path(), "晴天（测试）").unwrap();
        let renamed_raw = fs::read(&manifest_path).unwrap();
        let renamed: Value = serde_json::from_slice(&renamed_raw).unwrap();
        validate_against_schema(&renamed, &schema);
        assert_eq!(renamed["displayName"].as_str(), Some("晴天（测试）"));

        save_project_polish(rec.bundle_path(), false, &VocalPolishSettings::default()).unwrap();
        let polish_default_raw = fs::read(&manifest_path).unwrap();
        let polish_default: Value = serde_json::from_slice(&polish_default_raw).unwrap();
        validate_against_schema(&polish_default, &schema);
        assert!(polish_default.get("polish").is_none());
        assert!(polish_default["mix"].get("usePolishedVocal").is_none());

        save_project_polish(
            rec.bundle_path(),
            true,
            &VocalPolishSettings {
                preset: PolishPresetKind::WarmFolk,
                key_root: Some(4),
                scale: ScaleModeKind::Minor,
                key_manual: true,
                pitch_amount: 0.45,
                pitch_speed: 0.30,
                clarity: 0.55,
                reverb: 0.28,
                high_note_support: 0.48,
                room_clarity: 0.62,
                mix_glue: 0.70,
                note_edits: vec![NoteEditRecord {
                    note_id: 2,
                    semitone_offset: -2,
                    mode: NoteEditModeKind::Flatten,
                }],
            },
        )
        .unwrap();
        let polished_raw = fs::read(&manifest_path).unwrap();
        let polished: Value = serde_json::from_slice(&polished_raw).unwrap();
        validate_against_schema(&polished, &schema);
        assert_eq!(polished["mix"]["usePolishedVocal"].as_bool(), Some(true));
        assert_eq!(polished["polish"]["preset"].as_str(), Some("warm_folk"));

        save_project_trim(rec.bundle_path(), 1250.0, Some(4800.0)).unwrap();
        let trimmed_raw = fs::read(&manifest_path).unwrap();
        let trimmed: Value = serde_json::from_slice(&trimmed_raw).unwrap();
        validate_against_schema(&trimmed, &schema);
        assert_eq!(trimmed["mix"]["trimStartMs"].as_f64(), Some(1250.0));
        assert_eq!(trimmed["mix"]["trimEndMs"].as_f64(), Some(4800.0));

        // Resetting trim omits both optional keys for schema v1 compactness.
        save_project_trim(rec.bundle_path(), 0.0, None).unwrap();
        let untrimmed_raw = fs::read(&manifest_path).unwrap();
        let untrimmed: Value = serde_json::from_slice(&untrimmed_raw).unwrap();
        validate_against_schema(&untrimmed, &schema);
        assert!(untrimmed["mix"].get("trimStartMs").is_none());
        assert!(untrimmed["mix"].get("trimEndMs").is_none());
        assert_eq!(polished["polish"]["highNoteSupport"].as_f64(), Some(0.48));
        assert_eq!(polished["polish"]["roomClarity"].as_f64(), Some(0.62));
        assert_eq!(polished["polish"]["mixGlue"].as_f64(), Some(0.70));
        let (_, loaded_polished) = load_project_bundle(rec.bundle_path()).unwrap();
        assert_eq!(loaded_polished.polish.high_note_support, 0.48);
        assert_eq!(loaded_polished.polish.room_clarity, 0.62);
        assert_eq!(loaded_polished.polish.mix_glue, 0.70);

        if name == "with_bgm"
            && let Ok(dump_path) = std::env::var("SINGEE_SCHEMA_DUMP_PATH")
            && !dump_path.is_empty()
        {
            fs::write(&dump_path, &polished_raw).unwrap();
        }
    }

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn legacy_v1_polish_manifest_without_optional_sliders_conforms_to_schema() {
    let schema: Value =
        serde_json::from_slice(&fs::read(schema_path()).expect("read project.schema.json"))
            .expect("parse project.schema.json");
    let legacy_manifest: Value = serde_json::json!({
        "schemaVersion": 1,
        "projectId": "legacy_polish_01",
        "createdAt": "2026-12-18T11:00:00Z",
        "sampleRateHz": 48000,
        "tracks": {
            "vocalRaw": "vocal_raw.wav",
            "bgmRaw": "bgm_raw.wav"
        },
        "mix": {
            "vocalGainDb": 0.0,
            "bgmGainDb": 0.0,
            "usePolishedVocal": true
        },
        "polish": {
            "preset": "natural",
            "pitchAmount": 0.80,
            "pitchSpeed": 0.32,
            "clarity": 0.50,
            "reverb": 0.28
        }
    });
    validate_against_schema(&legacy_manifest, &schema);
}
