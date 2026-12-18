//! Validates that `FsTakeRecorder`, `save_project_mix`, and `rename_project` emit manifests
//! conforming strictly to `contracts/schema/project.schema.json`.

use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::Value;
use singee_project::domain::{AccompanimentModeKind, ProjectId};
use singee_project::infra::fs::{FsTakeRecorder, rename_project, save_project_mix};

fn validate_against_schema(manifest: &Value, schema: &Value) {
    let obj = manifest.as_object().expect("manifest must be a JSON object");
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
        assert!(obj.contains_key(*key), "manifest missing required key '{key}'");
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

    assert!(
        !obj["createdAt"]
            .as_str()
            .expect("createdAt must be string")
            .is_empty()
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
}

fn schema_path() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../contracts/schema/project.schema.json")
}

#[test]
fn recorded_manifests_conform_to_project_schema() {
    let schema: Value =
        serde_json::from_slice(&fs::read(schema_path()).expect("read project.schema.json"))
            .expect("parse project.schema.json");

    let root = std::env::temp_dir().join(format!(
        "singee-schema-contract-{}",
        std::process::id()
    ));
    let _ = fs::remove_dir_all(&root);
    fs::create_dir_all(&root).unwrap();

    for (name, mode, has_bgm) in [
        ("with_bgm", AccompanimentModeKind::SystemManagedMix, true),
        ("vocal_only", AccompanimentModeKind::ExternalMixVocalOnly, false),
        ("file_play", AccompanimentModeKind::FilePlayback, true),
        ("passthrough", AccompanimentModeKind::SystemPassthrough, true),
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
        assert!(manifest["mix"].get("originalVocalMix").is_none());
        assert!(manifest["mix"].get("useCleanVocal").is_none());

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

        if name == "with_bgm"
            && let Ok(dump_path) = std::env::var("SINGEE_SCHEMA_DUMP_PATH")
            && !dump_path.is_empty()
        {
            fs::write(&dump_path, &renamed_raw).unwrap();
        }
    }

    let _ = fs::remove_dir_all(&root);
}
