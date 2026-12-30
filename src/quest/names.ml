(* names — single source of truth for CLI doors, verbs, edges, states,
   flags, and E_* error codes across src/quest/ (codebase-diet clean.2,
   promoting docs/icebox/2026-11-22-names-constants.md). *)

(* ---------- doors ---------- *)
let door_q = "q"
let door_g_legacy = "g"
let door_harness = "harness"
let door_worktree = "worktree"
let door_config = "config"
let door_init_repo = "init-repo"
let door_hooks = "hooks"
let door_icebox = "icebox"
let door_warden = "warden"
let door_release = "release"
let door_db = "db"
let door_repo = "repo"
let door_ticket = "ticket"
let door_map = "map"
let door_red_ink = "red-ink"
let door_pass = "pass"
let door_tool = "tool"
let door_registry = "registry"
let door_log = "log"
(* Dispatch only: all_doors also reserves slugs in existing Books. *)
let door_code = "code"
let door_taste = "taste"

let all_doors =
  [ door_q; door_g_legacy; door_harness; door_worktree; door_config;
    door_init_repo; door_hooks; door_icebox; door_warden; door_release;
    door_db; door_repo; door_ticket; door_map; door_red_ink; door_pass;
    door_tool; door_registry; door_log; door_taste ]

(* ---------- verbs ---------- *)
let verb_c = "c"
let verb_create = "create"
let verb_r = "r"
let verb_read = "read"
let verb_u = "u"
let verb_update = "update"
let verb_d = "d"
let verb_delete = "delete"
let verb_dep = "dep"
let verb_approve = "approve"
let verb_diagram = "diagram"
let verb_metrics = "metrics"
let verb_brief = "brief"
let verb_desk = "desk"
let verb_derive = "derive"
let verb_inspect = "inspect"
let verb_remove = "remove"
let verb_prepare = "prepare"
let verb_check = "check"
let verb_exit = "exit"
let verb_list = "list"
let verb_land = "land"
let verb_prune = "prune"
let verb_human_log = "human-log"
let verb_query = "query"
let verb_scratchpad = "scratchpad"
let verb_wave = "wave"

let all_verbs =
  [ verb_c; verb_create; verb_r; verb_read; verb_u; verb_update;
    verb_d; verb_delete; verb_dep; verb_approve; verb_diagram; verb_metrics;
    verb_brief; verb_desk; verb_derive; verb_inspect; verb_remove;
    verb_prepare; verb_check; verb_exit; verb_list; verb_land; verb_prune;
    verb_human_log; verb_query; verb_scratchpad; verb_wave ]

(* ---------- edges ---------- *)
let edge_handoff = "handoff"
let edge_grade = "grade"
let edge_land = "land"
let edge_approve = "approve"
let edge_iterate = "iterate"
let edge_block = "block"
let edge_resume = "resume"

let all_edges =
  [ edge_handoff; edge_grade; edge_land; edge_approve; edge_iterate; edge_block; edge_resume ]

(* ---------- states ---------- *)
let st_proposed = "proposed"
let st_todo = "todo"
let st_handed_off = "handed_off"
let st_approved = "approved"
let st_landed = "landed"
let st_blocked = "blocked"
let st_deleted = "deleted"

let all_states =
  [ st_proposed; st_todo; st_handed_off; st_approved; st_landed; st_blocked; st_deleted ]

(* ---------- flags ---------- *)
let flag_reason = "--reason"
let flag_commit = "--commit"
let flag_verdict = "--verdict"
let flag_verify_verdict = "--verify-verdict"
let flag_mechanical = "--mechanical"
let flag_target = "--target"
let flag_type = "--type"
let flag_kind = "--kind"
let flag_allow_protected = "--allow-protected"
let flag_max_iterations = "--max-iterations"
let flag_outcome = "--outcome"
let flag_note = "--note"
let flag_file = "--file"
let flag_depends_on = "--depends-on"
let flag_format = "--format"
let flag_desk = "--desk"
let flag_role = "--role"
let flag_out = "--out"
let flag_prepare_desk = "--prepare-desk"
let flag_base = "--base"
let flag_prepare_grades = "--prepare-grades"
let flag_attempt = "--attempt"
let flag_release_desk = "--release-desk"
let flag_mode = "--mode"
let flag_lifecycle = "--lifecycle"
let flag_lifecycle_note = "--lifecycle-note"
let flag_domain = "--domain"
let flag_show = "--show"
let flag_expect_seq = "--expect-seq"

(* ---------- error codes ---------- *)
let e_usage = "E_USAGE"
let e_unbound_provider = "E_UNBOUND_PROVIDER"
let e_unknown_taste = "E_UNKNOWN_TASTE"
let e_not_interactive = "E_NOT_INTERACTIVE"
let e_provider_failed = "E_PROVIDER_FAILED"
let e_timeout = "E_TIMEOUT"
let e_invalid_response = "E_INVALID_RESPONSE"
let e_protocol_version = "E_PROTOCOL_VERSION"
let e_no_test_cases = "E_NO_TEST_CASES"
let e_not_found = "E_NOT_FOUND"
let e_exists = "E_EXISTS"
let e_illegal_edge = "E_ILLEGAL_EDGE"
let e_dirty_tree = "E_DIRTY_TREE"
let e_commit_mismatch = "E_COMMIT_MISMATCH"
let e_dependency = "E_DEPENDENCY"
let e_missing_ancestor = "E_MISSING_ANCESTOR"
let e_protected_file = "E_PROTECTED_FILE"
let e_doc_only_node = "E_DOC_ONLY_NODE"
let e_explore_bound = "E_EXPLORE_BOUND"
let e_dep_cycle = "E_DEP_CYCLE"
let e_human_required = "E_HUMAN_REQUIRED"
let e_stale_world = "E_STALE_WORLD"
let e_version_ahead = "E_VERSION_AHEAD"
let e_identity = "E_IDENTITY"
let e_invalid_plan = "E_INVALID_PLAN"
let e_invalid_spec = "E_INVALID_SPEC"
let e_not_handed_off = "E_NOT_HANDED_OFF"
let e_branch_checked_out = "E_BRANCH_CHECKED_OUT"
let e_worktree = "E_WORKTREE"
let e_main_worktree = "E_MAIN_WORKTREE"
let e_install_failed = "E_INSTALL_FAILED"
let e_remote_rejected = "E_REMOTE_REJECTED"
let e_release_exists = "E_RELEASE_EXISTS"
let e_gh_failed = "E_GH_FAILED"
let e_already_promoted = "E_ALREADY_PROMOTED"
let e_not_ready = "E_NOT_READY"
let e_not_fast_forward = "E_NOT_FAST_FORWARD"
let e_bump_missing = "E_BUMP_MISSING"
let e_merge_conflict = "E_MERGE_CONFLICT"
let e_verify_failed = "E_VERIFY_FAILED"
let e_invalid_config = "E_INVALID_CONFIG"
let e_invalid_concepts = "E_INVALID_CONCEPTS"
let e_lifecycle_missing = "E_LIFECYCLE_MISSING"
let e_io = "E_IO"
let e_ambiguous_map = "E_AMBIGUOUS_MAP"
let e_map_incomplete = "E_MAP_INCOMPLETE"
let e_db_error = "E_DB_ERROR"
let e_conflict = "E_CONFLICT"
let e_build_failed = "E_BUILD_FAILED"
let e_deploy_failed = "E_DEPLOY_FAILED"
let e_promote_unmet = "E_PROMOTE_UNMET"
let e_ack_invalid = "E_ACK_INVALID"
let e_ack_replay = "E_ACK_REPLAY"
let e_auto_land_ineligible = "E_AUTO_LAND_INELIGIBLE"

(* ---------- warning codes ---------- *)
let w_no_repo_config = "W_NO_REPO_CONFIG"
let w_local_skills_legacy = "W_LOCAL_SKILLS_LEGACY"
let w_pre_prod_major_clamped = "W_PRE_PROD_MAJOR_CLAMPED"
let w_worktree_prune_failed = "W_WORKTREE_PRUNE_FAILED"
let w_transcript_unreadable = "W_TRANSCRIPT_UNREADABLE"
let w_ticket_close_failed = "W_TICKET_CLOSE_FAILED"
