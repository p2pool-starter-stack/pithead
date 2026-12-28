from mining_dashboard import version as version_module
from mining_dashboard.version import resolve_version


class TestRelease:
    def test_version_with_no_git_metadata_is_a_release(self):
        info = resolve_version({"PITHEAD_VERSION": "1.3.0"})
        assert info == {"text": "v1.3.0", "title": "Pithead release v1.3.0", "dev": False}

    def test_leading_v_in_version_is_not_doubled(self):
        assert resolve_version({"PITHEAD_VERSION": "v2.0.1"})["text"] == "v2.0.1"

    def test_explicit_release_flag_wins_over_git_metadata(self):
        info = resolve_version(
            {
                "PITHEAD_VERSION": "1.3.0",
                "PITHEAD_RELEASE": "1",
                "PITHEAD_GIT_BRANCH": "main",
                "PITHEAD_GIT_COMMIT": "a1b2c3d",
            }
        )
        assert info["text"] == "v1.3.0"
        assert info["dev"] is False

    def test_release_flag_accepts_common_truthy_spellings(self):
        for val in ("1", "true", "TRUE", "yes", "on"):
            assert (
                resolve_version(
                    {
                        "PITHEAD_VERSION": "1.0.0",
                        "PITHEAD_RELEASE": val,
                        "PITHEAD_GIT_COMMIT": "deadbee",
                    }
                )["dev"]
                is False
            )


class TestDev:
    def test_branch_and_commit(self):
        info = resolve_version(
            {
                "PITHEAD_VERSION": "1.3.0",
                "PITHEAD_GIT_BRANCH": "feature/x",
                "PITHEAD_GIT_COMMIT": "a1b2c3d",
            }
        )
        assert info["text"] == "dev@a1b2c3d"
        assert info["dev"] is True
        assert "feature/x" in info["title"]
        assert "footer_commit" not in info

    def test_footer_fields_for_a_diy_source_build(self, tmp_path, monkeypatch):
        stamp = tmp_path / "BUILD_TIME"
        stamp.write_text("2026-01-15T10:30:00Z\n")
        monkeypatch.setattr(version_module, "BUILD_TIME_FILE", stamp)
        info = resolve_version(
            {
                "PITHEAD_VERSION": "1.3.0",
                "PITHEAD_GIT_BRANCH": "main",
                "PITHEAD_GIT_COMMIT": "a1b2c3d",
                "PITHEAD_GIT_COMMIT_FULL": "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2",
                "PITHEAD_BUILD_KIND": "DIY source",
            }
        )
        assert info["text"] == "dev@a1b2c3d"
        assert info["footer_commit"] == "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2"
        assert info["footer_branch"] == "main"
        assert info["footer_version"] == "1.3.0"
        assert info["footer_build_time"] == "2026-01-15T10:30:00Z"
        assert info["footer_kind"] == "DIY source"
        assert "footer_slot" not in info

    def test_dirty_marker_passes_through(self):
        info = resolve_version(
            {"PITHEAD_GIT_BRANCH": "main", "PITHEAD_GIT_COMMIT": "a1b2c3d-dirty"}
        )
        assert info["text"] == "dev@a1b2c3d-dirty"
        assert info["dev"] is True

    def test_a_longer_git_abbreviation_is_cut_like_the_appliance_one(self):
        full = "1cd8d094af8e4a696d444975aa203ccdd3af1124"
        for dirty in ("", "-dirty"):
            diy = resolve_version({"PITHEAD_GIT_COMMIT": "1cd8d094" + dirty})
            appliance = resolve_version({"PITHEAD_APPLIANCE_COMMIT": full + dirty})
            assert diy["text"] == appliance["text"] == "dev@1cd8d09" + dirty

    def test_an_address_in_the_branch_name_is_never_shown(self):
        for env in (
            {"PITHEAD_GIT_BRANCH": "fix/192.0.2.17-timeout", "PITHEAD_GIT_COMMIT": "a1b2c3d"},
            {
                "PITHEAD_APPLIANCE_BRANCH": "fix/192.0.2.17-timeout",
                "PITHEAD_APPLIANCE_COMMIT": "a" * 40,
            },
        ):
            info = resolve_version(env)
            assert "192.0.2.17" not in str(info)
            assert info["footer_branch"] == "fix/[address]-timeout"
            assert "fix/[address]-timeout" in info["title"]

    def test_a_versioned_build_with_a_commit_is_still_dev(self):
        info = resolve_version({"PITHEAD_VERSION": "1.3.0", "PITHEAD_GIT_COMMIT": "a1b2c3d"})
        assert info["dev"] is True
        assert info["text"] == "dev@a1b2c3d"

    def test_no_metadata_falls_back_to_generic_dev(self):
        info = resolve_version({})
        assert info == {"text": "dev build", "title": "Dev build", "dev": True}

    def test_blank_values_treated_as_absent(self):
        info = resolve_version(
            {"PITHEAD_VERSION": "  ", "PITHEAD_GIT_BRANCH": "", "PITHEAD_GIT_COMMIT": "  "}
        )
        assert info["text"] == "dev build"

    def test_appliance_record_overrides_the_release_image_values(self):
        info = resolve_version(
            {
                "PITHEAD_VERSION": "1.3.0",
                "PITHEAD_RELEASE": "1",
                "PITHEAD_GIT_COMMIT": "1111111",
                "PITHEAD_APPLIANCE_COMMIT": "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef",
                "PITHEAD_APPLIANCE_BRANCH": "topic",
                "PITHEAD_APPLIANCE_VERSION": "1.4.0",
                "PITHEAD_APPLIANCE_BUILD_TIME": "2026-01-02T03:04:05Z",
                "PITHEAD_BUILD_SLOT": "B",
            }
        )
        assert info["text"] == "dev@deadbee"
        assert info["dev"] is True
        assert info["footer_commit"] == "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
        assert info["footer_branch"] == "topic"
        assert info["footer_version"] == "1.4.0"
        assert info["footer_build_time"] == "2026-01-02T03:04:05Z"
        assert info["footer_kind"] == "appliance debug"
        assert info["footer_slot"] == "B"

    def test_dirty_appliance_build_is_marked_in_the_header_only(self):
        info = resolve_version(
            {"PITHEAD_APPLIANCE_COMMIT": "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef-dirty"}
        )
        assert info["text"] == "dev@deadbee-dirty"
        assert info["footer_commit"] == "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"

    def test_empty_footer_values_are_omitted(self, tmp_path, monkeypatch):
        monkeypatch.setattr(version_module, "BUILD_TIME_FILE", tmp_path / "missing")
        info = resolve_version({"PITHEAD_GIT_COMMIT": "a1b2c3d"})
        assert not [key for key in info if key.startswith("footer_")]
