(* release — pure semver, remote URL, version-file,
   and "What changed" release-notes engine. Zero I/O, zero git subprocesses;
   I/O lives in Release_io. *)

type bump = Major | Minor | Patch | None_bump

type drift_kind = None_drift | Doc_only | Code

let drift_kind_to_string = function
  | None_drift -> "none"
  | Doc_only -> "doc_only"
  | Code -> "code"

let has_bad_segment path =
  if path = "" then true
  else
    List.exists
      (fun seg -> seg = "" || seg = "." || seg = "..")
      (String.split_on_char '/' path)

let is_doc_only_path ~quest path =
  if has_bad_segment path then false
  else if Util.strip_prefix ~prefix:"docs/icebox/" path <> None then true
  else if Util.strip_prefix ~prefix:"docs/dossiers/" path <> None then true
  else
    match Util.strip_prefix ~prefix:"docs/quests/" path with
    | None -> false
    | Some rest ->
        (match String.split_on_char '/' rest with
         | slug :: _ :: _ when slug <> "" ->
             (match quest with Some q -> slug <> q | None -> true)
         | _ -> false)

let makefile_has_target ~target text =
  let prefix = target ^ ":" in
  String.split_on_char '\n' text
  |> List.exists (fun line -> Util.strip_prefix ~prefix line <> None)

type semver = { major : int; minor : int; patch : int }

type release_target = GitHub of string | Local_tag

type node_summary = {
  node_id : string;
  state : string;
  commit : string option;
  subject : string;
}

type quest_meta = {
  status : string option;
  bump : string option;
  lifecycle : string option;
  title : string;
  tldr : string;
  closes_tickets : (int list, string list) result;
}

type clamp_warning = {
  cw_code : string;
  cw_declared_bump : bump;
  cw_effective_bump : bump;
  cw_lifecycle : Backpack.lifecycle;
  cw_lifecycle_source : Quest_spec.lifecycle_source;
  cw_message : string;
}

type release_notes = {
  tag : string;
  title : string;
  body : string;
}

let empty_quest_meta = {
  status = None;
  bump = None;
  lifecycle = None;
  title = "";
  tldr = "";
  closes_tickets = Ok [];
}

(* Leniently extract release metadata from quest.json even if optional or
   CLI-overridable fields like bump are absent. closes_tickets keeps its
   validation Result so bp3 release fails E_INVALID_SPEC pre-CAS on typos. *)
let parse_quest_json raw =
  try
    match Yojson.Safe.from_string raw with
    | `Assoc fs as j ->
        let str_opt k =
          match List.assoc_opt k fs with
          | Some (`String s) ->
              let t = String.trim s in
              if t = "" then None else Some t
          | _ -> None in
        let closes_tickets =
          Json_decode.opt_field_default "closes_tickets" []
            (Json_decode.pos_unique_ints ~field:"closes_tickets") j in
        {
          status = str_opt "status";
          bump = str_opt "bump";
          lifecycle = str_opt "lifecycle";
          title = Option.value (str_opt "title") ~default:"";
          tldr = Option.value (str_opt "tldr") ~default:"";
          closes_tickets;
        }
    | _ -> empty_quest_meta
  with Yojson.Json_error _ -> empty_quest_meta

let parse_bump = function
  | "major" -> Some Major
  | "minor" -> Some Minor
  | "patch" -> Some Patch
  | "none" -> Some None_bump
  | _ -> None

let bump_to_string = function
  | Major -> "major"
  | Minor -> "minor"
  | Patch -> "patch"
  | None_bump -> "none"

let bump_rank = function
  | None_bump -> 0
  | Patch -> 1
  | Minor -> 2
  | Major -> 3

let max_bump ?(default = Minor) = function
  | [] -> default
  | first :: rest ->
      List.fold_left
        (fun acc b -> if bump_rank b > bump_rank acc then b else acc)
        first rest

let resolve_bump ~lifecycle ~declared_bump ~explicit_bump =
  match explicit_bump with
  | Some b -> (b, None)
  | None ->
      (match lifecycle, declared_bump with
       | Some ((Backpack.Alpha | Backpack.Beta) as lc, src), Major ->
           let lc_s = Backpack.lifecycle_to_string lc in
           let src_s = Quest_spec.lifecycle_source_to_string src in
           let warn = {
             cw_code = Names.w_pre_prod_major_clamped;
             cw_declared_bump = Major;
             cw_effective_bump = Minor;
             cw_lifecycle = lc;
             cw_lifecycle_source = src;
             cw_message =
               Printf.sprintf
                 "Clamped declared major bump to minor under lifecycle=%s (source=%s); pass --bump major to override."
                 lc_s src_s;
           } in
           (Minor, Some warn)
       | _ -> (declared_bump, None))

let clamp_warning_to_json cw =
  `Assoc [
    ("code", `String cw.cw_code);
    ("declared_bump", `String (bump_to_string cw.cw_declared_bump));
    ("effective_bump", `String (bump_to_string cw.cw_effective_bump));
    ("lifecycle", `String (Backpack.lifecycle_to_string cw.cw_lifecycle));
    ("lifecycle_source", `String (Quest_spec.lifecycle_source_to_string cw.cw_lifecycle_source));
    ("message", `String cw.cw_message);
  ]

let is_ascii_digit c = c >= '0' && c <= '9'

let parse_strict_uint s =
  let n = String.length s in
  if n = 0 then None
  else if n > 1 && s.[0] = '0' then None
  else
    let rec ok i = i >= n || (is_ascii_digit s.[i] && ok (i + 1)) in
    if ok 0 then int_of_string_opt s else None

let parse_semver_str s =
  match String.split_on_char '.' (String.trim s) with
  | [ a; b; c ] ->
      (match parse_strict_uint a, parse_strict_uint b, parse_strict_uint c with
       | Some major, Some minor, Some patch -> Some { major; minor; patch }
       | _ -> None)
  | _ -> None

let parse_semver_tag tag =
  let t = String.trim tag in
  if String.length t >= 2 && t.[0] = 'v' && is_ascii_digit t.[1] then
    parse_semver_str (String.sub t 1 (String.length t - 1))
  else None

let format_semver v = Printf.sprintf "%d.%d.%d" v.major v.minor v.patch
let format_tag v = "v" ^ format_semver v

let compare_semver a b =
  let c1 = Int.compare a.major b.major in
  if c1 <> 0 then c1
  else
    let c2 = Int.compare a.minor b.minor in
    if c2 <> 0 then c2
    else Int.compare a.patch b.patch

let latest_semver_tag tags =
  List.fold_left
    (fun acc raw ->
      match parse_semver_tag raw with
      | None -> acc
      | Some v ->
          (match acc with
           | None -> Some v
           | Some cur -> if compare_semver v cur > 0 then Some v else acc))
    None tags

let next_semver prev = function
  | None_bump -> None
  | bump ->
      let base = Option.value prev ~default:{ major = 0; minor = 0; patch = 0 } in
      (match bump with
       | Major -> Some { major = base.major + 1; minor = 0; patch = 0 }
       | Minor -> Some { major = base.major; minor = base.minor + 1; patch = 0 }
       | Patch -> Some { major = base.major; minor = base.minor; patch = base.patch + 1 }
       | None_bump -> None)

(* ---------- GitHub remote detection ---------- *)

let valid_gh_segment s =
  let n = String.length s in
  if n = 0 || s = "." || s = ".." then false
  else
    let ok c =
      (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
      || (c >= '0' && c <= '9') || c = '-' || c = '_' || c = '.' in
    let rec loop i = i >= n || (ok s.[i] && loop (i + 1)) in
    loop 0

let strip_suffix ~suffix s =
  let plen = String.length suffix and slen = String.length s in
  if slen >= plen && String.sub s (slen - plen) plen = suffix then
    String.sub s 0 (slen - plen)
  else s

let parse_github_repo raw_url =
  let u = String.trim raw_url in
  let rest_opt =
    match Util.strip_prefix ~prefix:"git@github.com:" u with
    | Some r -> Some r
    | None ->
        (match Util.strip_prefix ~prefix:"ssh://git@github.com/" u with
         | Some r -> Some r
         | None ->
             (match Util.strip_prefix ~prefix:"https://github.com/" u with
              | Some r -> Some r
              | None -> Util.strip_prefix ~prefix:"http://github.com/" u)) in
  match rest_opt with
  | None -> None
  | Some path ->
      let path = strip_suffix ~suffix:"/" path in
      let path = strip_suffix ~suffix:".git" path in
      (match String.split_on_char '/' path with
       | [ owner; repo ] when valid_gh_segment owner && valid_gh_segment repo ->
           Some (owner ^ "/" ^ repo)
       | _ -> None)

let classify_remote = function
  | Some url ->
      (match parse_github_repo url with
       | Some slug -> GitHub slug
       | None -> Local_tag)
  | None -> Local_tag

(* ---------- version file rewriting ---------- *)

let extract_bp3_version_literal line =
  let t = String.trim line in
  match Util.strip_prefix ~prefix:"let bp3_version = \"" t with
  | None -> None
  | Some rest ->
      let len = String.length rest in
      if len < 2 || rest.[len - 1] <> '"' then None
      else
        let ver = String.sub rest 0 (len - 1) in
        if ver <> String.trim ver then None
        else
          match parse_semver_str ver with
          | Some _ -> Some ver
          | None -> None

let sync_bp3_version ~new_version text =
  let (matches, rev_updated) =
    String.split_on_char '\n' text
    |> List.fold_left
         (fun (count, acc) l ->
           match extract_bp3_version_literal l with
           | Some _ ->
               (count + 1, Printf.sprintf "let bp3_version = \"%s\"" new_version :: acc)
           | None -> (count, l :: acc))
         (0, []) in
  match matches with
  | 1 -> Ok (String.concat "\n" (List.rev rev_updated))
  | 0 -> Error "src/quest/gitx.ml: let bp3_version = \"...\" line not found"
  | n -> Error (Printf.sprintf "src/quest/gitx.ml: expected 1 bp3_version line, found %d" n)

let is_strict_version_file blob =
  let n = String.length blob in
  let s =
    if n > 0 && blob.[n - 1] = '\n' then String.sub blob 0 (n - 1) else blob in
  not (String.contains s '\n')
  && s = String.trim s
  && parse_semver_str s <> None

let is_version_candidate ~repo_mode path =
  (repo_mode = "self" && path = "src/quest/gitx.ml")
  || (repo_mode <> "self" && path = "VERSION")

let is_pure_version_bump ~repo_mode ~path ~before ~after =
  match before, after with
  | Some b, Some a ->
      if repo_mode = "self" && path = "src/quest/gitx.ml" then
        (match sync_bp3_version ~new_version:"0.0.0" b,
               sync_bp3_version ~new_version:"0.0.0" a with
         | Ok nb, Ok na -> String.equal nb na
         | _ -> false)
      else if repo_mode <> "self" && path = "VERSION" then
        is_strict_version_file b && is_strict_version_file a
      else false
  | _ -> false

let classify_drift ~quest ~repo_mode ~blob_pair drifted_files =
  let is_safe path =
    if is_doc_only_path ~quest path then true
    else if is_version_candidate ~repo_mode path then
      let (before, after) = blob_pair path in
      is_pure_version_bump ~repo_mode ~path ~before ~after
    else false in
  if List.for_all is_safe drifted_files then Doc_only
  else Code

(* ---------- "What changed" renderers ---------- *)

let short_sha sha =
  if String.length sha >= 7 then String.sub sha 0 7 else sha

let breaking_flags ~declared_bump ~bump ~clamp_warn =
  (declared_bump = Major || bump = Major, clamp_warn <> None)

let render_breaking_section ~breaking ~clamped =
  if not breaking then ""
  else
    let note =
      if clamped then
        "This release includes breaking changes (declared major bump, clamped to minor under pre-prod lifecycle)."
      else
        "This release includes breaking changes (major bump)." in
    "## Breaking changes\n- " ^ note ^ "\n\n"

let render_what_changed_for ?(breaking = false) ?(clamped = false)
    ~quest_path ~quest ~tag ~prev_tag ~(meta : quest_meta) ~nodes ~commit_subjects () =
  let title =
    if meta.title <> "" then Printf.sprintf "%s — %s" tag meta.title else tag in
  let buf = Buffer.create 256 in
  Printf.bprintf buf "# %s\n\n" title;
  if meta.tldr <> "" then Printf.bprintf buf "%s\n\n" meta.tldr;
  Buffer.add_string buf (render_breaking_section ~breaking ~clamped);
  Buffer.add_string buf "## What changed\n";
  (match nodes with
   | _ :: _ ->
       List.iter
         (fun n ->
           let sha_part =
             match n.commit with
             | Some c when c <> "" -> Printf.sprintf " (%s)" (short_sha c)
             | _ -> "" in
           let desc = if String.trim n.subject <> "" then String.trim n.subject else n.state in
           Printf.bprintf buf "- `%s`: %s%s\n" n.node_id desc sha_part)
         nodes
   | [] ->
       (match commit_subjects with
        | _ :: _ ->
            List.iter (fun s -> Printf.bprintf buf "- %s\n" (String.trim s)) commit_subjects
        | [] -> Printf.bprintf buf "- Promoted quest `%s`\n" quest));
  Printf.bprintf buf "\nQuest: `%s`\n" quest_path;
  Printf.bprintf buf "Previous tag: %s\n" (Option.value prev_tag ~default:"none");
  { tag; title; body = Buffer.contents buf }

let render_what_changed ?(breaking = false) ?(clamped = false)
    ~quest ~tag ~prev_tag ~(meta : quest_meta) ~nodes ~commit_subjects () =
  render_what_changed_for ~breaking ~clamped
    ~quest_path:(Printf.sprintf "docs/quests/%s/quest.json" quest)
    ~quest ~tag ~prev_tag ~meta ~nodes ~commit_subjects ()

let render_commit_what_changed ~sha ~subject ~body ~tag ~prev_tag ~commit_subjects =
  let subj = String.trim subject in
  let title = if subj <> "" then Printf.sprintf "%s — %s" tag subj else tag in
  let buf = Buffer.create 256 in
  Printf.bprintf buf "# %s\n\n" title;
  let body_trim = String.trim body in
  if body_trim <> "" then Printf.bprintf buf "%s\n\n" body_trim;
  Buffer.add_string buf "## What changed\n";
  (match commit_subjects with
   | _ :: _ ->
       List.iter (fun s -> Printf.bprintf buf "- %s\n" (String.trim s)) commit_subjects
   | [] ->
       let label = if subj <> "" then subj else "Release commit" in
       Printf.bprintf buf "- %s (%s)\n" label (short_sha sha));
  Printf.bprintf buf "\nCommit: `%s`\n" (short_sha sha);
  Printf.bprintf buf "Previous tag: %s\n" (Option.value prev_tag ~default:"none");
  { tag; title; body = Buffer.contents buf }

type map_quest_summary = {
  mq_slug : string;
  mq_label : string option;
  mq_summary : string;
}

let render_map_what_changed ?(breaking = false) ?(clamped = false)
    ~map_id ~map_title ~map_tldr ~map_path
    ~tag ~prev_tag ~promoted ~commit_subjects () =
  let title =
    if String.trim map_title <> "" then Printf.sprintf "%s — %s" tag (String.trim map_title)
    else Printf.sprintf "%s — %s" tag map_id in
  let buf = Buffer.create 256 in
  Printf.bprintf buf "# %s\n\n" title;
  if String.trim map_tldr <> "" then Printf.bprintf buf "%s\n\n" (String.trim map_tldr);
  Buffer.add_string buf (render_breaking_section ~breaking ~clamped);
  Buffer.add_string buf "## What changed\n";
  (match promoted with
   | _ :: _ ->
       List.iter
         (fun q ->
           let lbl = match q.mq_label with
             | Some l when String.trim l <> "" -> Printf.sprintf " (%s)" (String.trim l)
             | _ -> "" in
           let desc = if String.trim q.mq_summary <> "" then String.trim q.mq_summary else q.mq_slug in
           Printf.bprintf buf "- `%s`%s: %s\n" q.mq_slug lbl desc)
         promoted
   | [] ->
       (match commit_subjects with
        | _ :: _ ->
            List.iter (fun s -> Printf.bprintf buf "- %s\n" (String.trim s)) commit_subjects
        | [] -> Printf.bprintf buf "- Promoted map `%s`\n" map_id));
  Printf.bprintf buf "\nMap: `%s`\n" map_path;
  Printf.bprintf buf "Previous tag: %s\n" (Option.value prev_tag ~default:"none");
  { tag; title; body = Buffer.contents buf }

(* ---------- post-release desk cleanup classification (clean.1) ---------- *)

type desk_state = Desk_missing | Desk_clean | Desk_dirty | Desk_corrupt

type desk_cleanup_action =
  | Release_desk
  | Keep_desk of { reason : string; warning : string }

let classify_desk_cleanup = function
  | Desk_missing | Desk_clean -> Release_desk
  | Desk_dirty -> Keep_desk { reason = "dirty"; warning = "W_DESK_DIRTY_KEPT" }
  | Desk_corrupt -> Keep_desk { reason = "cleanup_failed"; warning = "W_DESK_CLEANUP_FAILED" }

(* ---------- Preview digest & chat-LGTM owner consent verification (#122) ---------- *)

type preview_scope = {
  ps_repo : string;
  ps_mode : string;
  ps_target_id : string;
  ps_source_sha : string;
  ps_target_branch : string;
  ps_target_base_sha : string;
  ps_tag : string option;
  ps_no_gh : bool;
  ps_no_deploy : bool;
  ps_remote : string;
  ps_skip_verify : bool;
  ps_ticket_id : int option;
}

type ack_proof = {
  ap_session_id : string;
  ap_turn_step : int;
  ap_preview_digest : string;
  ap_owner_quote : string;
  ap_turn_ts : string;
}

type auto_land_mode = Quest_mode | Commit_mode | Map_mode

type auto_land_check = {
  al_eligible : bool;
  al_reasons : string list;
}

type auto_land_proof = {
  al_policy_commit : string;
  al_ticket_id : int option;
}

type release_auth =
  | Manual_human
  | Chat_ack of ack_proof
  | Auto_land of auto_land_proof

let preview_scope_to_json (s : preview_scope) =
  `Assoc ([
    ("repo", `String s.ps_repo);
    ("mode", `String s.ps_mode);
    ("target_id", `String s.ps_target_id);
    ("source_sha", `String s.ps_source_sha);
    ("target_branch", `String s.ps_target_branch);
    ("target_base_sha", `String s.ps_target_base_sha);
    ("tag", match s.ps_tag with Some t -> `String t | None -> `Null);
    ("no_gh", `Bool s.ps_no_gh);
    ("no_deploy", `Bool s.ps_no_deploy);
    ("remote", `String s.ps_remote);
  ] @ (if s.ps_skip_verify then [ ("skip_verify", `Bool true) ] else [])
    @ (match s.ps_ticket_id with Some tid -> [ ("ticket_id", `Int tid) ] | None -> []))

let append_skip_verify_note ~reason (notes : release_notes) =
  let r = String.trim reason in
  let suffix =
    Printf.sprintf "\n## Verification override\n- Merged-tree verification skipped (--skip-verify): %s\n"
      (if r = "" then "owner override" else r) in
  { notes with body = notes.body ^ suffix }

let preview_digest_of_scope (s : preview_scope) =
  let canonical = Yojson.Safe.to_string (preview_scope_to_json s) in
  Digest.to_hex (Digest.string canonical)

let is_ascii_letter c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')

let is_word_char c =
  is_ascii_letter c || (c >= '0' && c <= '9') || c = '\'' || c = '-' || c = '_'

let normalize_smart_quotes s =
  let n = String.length s in
  let buf = Buffer.create n in
  let rec go i =
    if i >= n then ()
    else if i + 2 < n && s.[i] = '\xe2' && s.[i + 1] = '\x80' then
      match s.[i + 2] with
      | '\x98' | '\x99' -> Buffer.add_char buf '\''; go (i + 3)
      | '\x9c' | '\x9d' -> Buffer.add_char buf '"'; go (i + 3)
      | _ -> Buffer.add_char buf s.[i]; go (i + 1)
    else begin
      Buffer.add_char buf s.[i];
      go (i + 1)
    end in
  go 0;
  Buffer.contents buf

let strip_quoted_segments raw =
  let norm = normalize_smart_quotes raw in
  let non_blockquote =
    String.split_on_char '\n' norm
    |> List.filter (fun ln ->
           let t = String.trim ln in
           not (String.starts_with ~prefix:">" t))
    |> String.concat "\n" in
  let n = String.length non_blockquote in
  let buf = Buffer.create n in
  let rec go i in_q =
    if i >= n then ()
    else
      let c = non_blockquote.[i] in
      match in_q with
      | Some q ->
          if c = q then (Buffer.add_char buf ' '; go (i + 1) None)
          else go (i + 1) in_q
      | None ->
          if c = '"' || c = '`' then go (i + 1) (Some c)
          else if c = '\'' && (i = 0 || not (is_ascii_letter non_blockquote.[i - 1])) then
            go (i + 1) (Some '\'')
          else begin
            Buffer.add_char buf c;
            go (i + 1) None
          end in
  go 0 None;
  Buffer.contents buf

let tokenize_words s =
  let n = String.length s in
  let rec go i acc =
    if i >= n then List.rev acc
    else if not (is_word_char s.[i]) then go (i + 1) acc
    else
      let rec finish j =
        if j < n && is_word_char s.[j] then finish (j + 1) else j in
      let j = finish i in
      let tok = String.sub s i (j - i) in
      go j (tok :: acc) in
  go 0 []

let has_phrase_words words phrase =
  let pwords = tokenize_words phrase in
  let rec match_prefix xs ys =
    match xs, ys with
    | _, [] -> true
    | x :: xr, y :: yr when x = y -> match_prefix xr yr
    | _ -> false in
  let rec scan = function
    | [] -> false
    | _ :: tl as all -> match_prefix all pwords || scan tl in
  pwords <> [] && scan words

let preview_matches_scope ~target_id ~tag ~preview_digest preceding_text =
  let p_low = String.lowercase_ascii preceding_text in
  let target_low = String.lowercase_ascii (String.trim target_id) in
  let digest_low = String.lowercase_ascii (String.trim preview_digest) in
  let has_digest = digest_low <> "" && Util.contains_sub p_low digest_low in
  let has_target =
    target_low <> ""
    && (Util.contains_sub p_low target_low
        || (String.length target_low >= 7
            && Util.contains_sub p_low (String.sub target_low 0 7))) in
  let has_tag =
    match tag with
    | None -> true
    | Some t ->
        let t_low = String.lowercase_ascii (String.trim t) in
        t_low = "" || Util.contains_sub p_low t_low in
  has_digest && has_target && has_tag

let has_negation_or_question ~raw words =
  let negation_or_defer_words = [
    "not"; "never"; "cannot"; "can't"; "cant"; "don't"; "dont";
    "won't"; "wont"; "shouldn't"; "shouldnt"; "wouldn't"; "wouldnt";
    "couldn't"; "couldnt"; "didn't"; "didnt"; "doesn't"; "doesnt";
    "isn't"; "isnt"; "aren't"; "arent";
    "hold"; "pause"; "defer"; "later"; "wait"; "stop";
    "cancel"; "abort"; "reject"; "nope"; "nah"; "nack"; "nevermind";
    "before"; "unless"; "until"; "except"; "without"; "instead";
    "if"; "when"; "once"; "maybe"; "perhaps"; "assuming"; "provided";
    "but"; "however"; "first"; "after";
    "fix"; "change"; "edit"; "update"; "recheck"; "check"; "review";
    "debug"; "investigate"; "revert"; "rollback"; "skip"; "block";
  ] in
  let hard_phrases = [
    "do not"; "never mind"; "no release"; "no ship"; "no promote";
  ] in
  let benign_no_followers = [
    "gh"; "deploy"; "blockers"; "issues"; "problem"; "problems"; "worries";
  ] in
  let rec has_refusal_no = function
    | [] -> false
    | [ "no" ] -> true
    | "no" :: next :: rest ->
        if List.mem next benign_no_followers then has_refusal_no rest
        else true
    | _ :: rest -> has_refusal_no rest in
  String.contains raw '?'
  || has_refusal_no words
  || List.exists (fun w -> List.mem w negation_or_defer_words) words
  || List.exists (has_phrase_words words) hard_phrases

let looks_like_node_approval_only words =
  let mentions_release =
    List.exists (fun w -> List.mem w [ "release"; "promote"; "tag" ]) words in
  let mentions_node_or_red_ink =
    has_phrase_words words "bp3 q approve"
    || List.exists (fun w -> List.mem w [ "human-actor"; "human-gate"; "red-ink"; "slice" ]) words
    || List.exists (fun w -> w = "node" || w = "nodes" || String.starts_with ~prefix:"node-" w) words in
  mentions_node_or_red_ink && not mentions_release

let is_all_digits s =
  let n = String.length s in
  n > 0 &&
  (let rec ok i = i >= n || (is_ascii_digit s.[i] && ok (i + 1)) in ok 0)

let is_version_words = function
  | v :: rest
    when String.length v >= 2 && v.[0] = 'v'
         && is_all_digits (String.sub v 1 (String.length v - 1)) ->
      List.for_all is_all_digits rest
  | _ -> false

let has_positive_release_ack words =
  let strong_words = [ "lgtm"; "shipit"; "sgtm" ] in
  let single_confirm_words = [
    "yes"; "yep"; "yup"; "ok"; "okay"; "go";
    "ship"; "approve"; "approved"; "proceed"; "release"; "promote";
  ] in
  let strong_phrases = [
    "ship it"; "ship this"; "ship now";
    "go ahead"; "go for it"; "go now";
    "looks good"; "good to go";
    "good to release"; "good to ship"; "good to promote";
    "release it"; "release this"; "release now";
    "promote it"; "promote this"; "promote now";
    "do it"; "do the release";
    "let's ship"; "lets ship"; "let's release"; "lets release";
    "let's promote"; "lets promote";
    "ok to release"; "ok to ship"; "ok to promote";
    "approved to release"; "approved to ship"; "approved for release";
    "approve release"; "approve the release";
    "yes release"; "yes ship"; "yes promote"; "yes proceed"; "yes approve";
    "yep release"; "yep ship"; "yep promote";
    "go release"; "go ship"; "go promote";
    "please release"; "please ship"; "please promote";
    "proceed with release"; "proceed with the release";
  ] in
  let is_short_confirm = function
    | [ w ] -> List.mem w single_confirm_words
    | [ a; b ]
      when List.mem a [ "yes"; "yep"; "yup"; "ok"; "okay"; "go"; "please" ]
           && List.mem b [ "please"; "thanks"; "go"; "ship"; "release"; "promote";
                           "proceed"; "approved"; "approve"; "ahead" ] ->
        true
    | a :: rest when List.mem a [ "release"; "ship"; "promote" ] && is_version_words rest ->
        true
    | _ -> false in
  List.exists (fun w -> List.mem w strong_words) words
  || List.exists (has_phrase_words words) strong_phrases
  || is_short_confirm words

let verify_release_consent_turn ~target_id ~tag ~preview_digest
    ~source_commit_ts ~preceding_text (turn : Tx.human_turn) : (string, string) result =
  if turn.Tx.ht_source <> "user_input" && turn.Tx.ht_source <> "ask_question" then
    Error "not_owner_turn"
  else
    let raw = String.trim turn.Tx.ht_human_said in
    if raw = "" then Error "empty_owner_turn"
    else
      match source_commit_ts with
      | Some src_ts when turn.Tx.ht_ts <= 0.0 || turn.Tx.ht_ts < src_ts ->
          Error "predates_source_commit"
      | _ ->
          if not (preview_matches_scope ~target_id ~tag ~preview_digest preceding_text) then
            Error "missing_release_preview"
          else
            let unquoted = String.lowercase_ascii (Tx.collapse_ws (strip_quoted_segments raw)) in
            let words = tokenize_words unquoted in
            if words = [] then Error "quoted_or_non_consent"
            else if has_negation_or_question ~raw words then
              Error "negated_or_deferred"
            else if looks_like_node_approval_only words then
              Error "node_approval_only"
            else if has_positive_release_ack words then Ok raw
            else Error "missing_release_consent"

(* ---------- Up-front auto-land eligibility & tag trailers (#174) ---------- *)

let parse_quest_auto_land raw =
  try
    match Yojson.Safe.from_string raw with
    | `Assoc fs ->
        (match List.assoc_opt "auto_land" fs with
         | Some (`Bool b) -> Some b
         | _ -> None)
    | _ -> None
  with Yojson.Json_error _ -> None

let is_auto_land_blocked_path ~mode path =
  if has_bad_segment path then true
  else if
    path = Layout.manifest_file
    || path = "Makefile"
    || path = "test/suites.tsv"
    || path = "scripts/receipt"
    || path = "scripts/red-first"
    || path = "scripts/run-suites"
    || path = "scripts/install-bp3.sh"
    || path = "scripts/shell-files"
    || Util.strip_prefix ~prefix:"plans/" path <> None
    || Util.strip_prefix ~prefix:"scripts/check-" path <> None
    || Util.strip_prefix ~prefix:"scripts/release-" path <> None
    || Util.strip_prefix ~prefix:".github/" path <> None
  then true
  else
    match mode with
    | Commit_mode ->
        Util.strip_prefix ~prefix:"docs/quests/" path <> None
        && Filename.basename path = "quest.json"
    | Quest_mode | Map_mode -> false

let evaluate_auto_land
    ~policy_auto_land
    ~lifecycle
    ~mode
    ~declared_bump
    ~effective_bump
    ~work_item_opted_in
    ~changed_paths
    ~context_protected_changed
    ~quest_header_changed
    ~has_high_blast_node
    ~worktree_blockers
    ~beta_deploy_requires_human
    ~gate_cmd_present =
  let when_ cond r = if cond then [ r ] else [] in
  let lifecycle_reasons =
    match lifecycle with
    | Some Backpack.Prod -> [ "lifecycle_prod_forbidden" ]
    | None -> [ "lifecycle_missing" ]
    | Some (Backpack.Alpha | Backpack.Beta) -> [] in
  let blocked_paths =
    changed_paths
    |> List.filter (is_auto_land_blocked_path ~mode)
    |> List.sort_uniq String.compare
    |> List.map (fun p -> "protected_path:" ^ p) in
  let reasons =
    lifecycle_reasons
    @ when_ (policy_auto_land = Some false) "repo_policy_disabled"
    @ when_ (not work_item_opted_in) "work_item_not_opted_in"
    @ when_ (mode = Map_mode) "map_mode_forbidden"
    @ when_ (declared_bump = Major || effective_bump = Major) "major_bump_forbidden"
    @ when_ (mode = Commit_mode && effective_bump <> Patch) "commit_mode_patch_only"
    @ when_ has_high_blast_node "high_blast_radius_node"
    @ when_ context_protected_changed "protected_context_chapters"
    @ when_ quest_header_changed "quest_header_modified"
    @ blocked_paths
    @ when_ (worktree_blockers <> []) "worktree_blockers_present"
    @ when_ beta_deploy_requires_human "beta_deploy_requires_human"
    @ when_ (mode = Commit_mode && not gate_cmd_present) "missing_execution_gate" in
  { al_eligible = (reasons = []); al_reasons = reasons }

let auto_land_check_to_json (c : auto_land_check) =
  `Assoc [
    ("eligible", `Bool c.al_eligible);
    ("reasons", `List (List.map (fun s -> `String s) c.al_reasons));
  ]

let append_approver_trailers ~approver ?ticket_id (notes : release_notes) =
  let lines =
    [ "Approver: " ^ String.trim approver ]
    @ (match ticket_id with
       | Some tid -> [ Printf.sprintf "Ticket: #%d" tid ]
       | None -> []) in
  let trailer_block = String.concat "\n" lines ^ "\n" in
  let body = notes.body in
  let sep =
    if body = "" then ""
    else if String.ends_with ~suffix:"\n\n" body then ""
    else if String.ends_with ~suffix:"\n" body then "\n"
    else "\n\n" in
  { notes with body = body ^ sep ^ trailer_block }

let parse_approver_trailer body =
  String.split_on_char '\n' body
  |> List.fold_left
       (fun acc ln ->
         let t = String.trim ln in
         match Util.strip_prefix ~prefix:"Approver:" t with
         | Some rest ->
             let v = String.trim rest in
             if v = "" then acc else Some v
         | None -> acc)
       None
