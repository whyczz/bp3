(* migrate_md — reusable, idempotent, lossless converter from legacy bp3
   markdown operational files (QUEST.md, NODE.md, LOG.md, FEEDBACK.md,
   ICEBOX.md, docs/icebox/*.md, and optional root governance files
   CONSTRAINTS.md, GRADING.md, CONTEXT.md, docs/concepts.json) into
   schema-v1 JSON books preserving verbatim markdown in legacy_markdown. *)

let trim = String.trim

let starts_with ~prefix s = String.starts_with ~prefix s

let strip_prefix ~prefix s =
  if starts_with ~prefix s then
    Some (String.sub s (String.length prefix) (String.length s - String.length prefix))
  else None

let split_lines s = String.split_on_char '\n' s

let strip_quotes s =
  let t = trim s in
  let n = String.length t in
  if n >= 2 && ((t.[0] = '"' && t.[n - 1] = '"') || (t.[0] = '\'' && t.[n - 1] = '\'')) then
    String.sub t 1 (n - 2)
  else t

let slugify s =
  let n = String.length s in
  let buf = Buffer.create n in
  let prev_dash = ref true in
  for i = 0 to n - 1 do
    let c = Char.lowercase_ascii s.[i] in
    if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') then begin
      Buffer.add_char buf c;
      prev_dash := false
    end else if not !prev_dash then begin
      Buffer.add_char buf '-';
      prev_dash := true
    end
  done;
  let raw = Buffer.contents buf in
  let len = String.length raw in
  let trimmed =
    if len > 0 && raw.[len - 1] = '-' then String.sub raw 0 (len - 1) else raw in
  if trimmed = "" then "item" else trimmed

(* ---------- Markdown parsing helpers (pure) ---------- *)

let parse_frontmatter raw =
  let lines = split_lines raw in
  match lines with
  | first :: rest when trim first = "---" ->
      let rec collect acc = function
        | [] -> ([], raw)
        | line :: tl when trim line = "---" ->
            (List.rev acc, String.concat "\n" tl)
        | line :: tl ->
            let t = trim line in
            let acc =
              if t = "" || (String.length t > 0 && t.[0] = '#') then acc
              else
                match String.index_opt t ':' with
                | Some i when i > 0 ->
                    let k = String.lowercase_ascii (trim (String.sub t 0 i)) in
                    let v = strip_quotes (String.sub t (i + 1) (String.length t - i - 1)) in
                    (k, v) :: acc
                | _ -> acc in
            collect acc tl in
      collect [] rest
  | _ -> ([], raw)

let fm_get fm k =
  match List.assoc_opt (String.lowercase_ascii k) fm with
  | Some v when trim v <> "" -> Some (trim v)
  | _ -> None

let first_heading body =
  let rec go = function
    | [] -> None
    | line :: rest ->
        let t = trim line in
        if starts_with ~prefix:"# " t then
          let h = trim (String.sub t 2 (String.length t - 2)) in
          if h <> "" then Some h else go rest
        else go rest in
  go (split_lines body)

let extract_section body heading_prefixes =
  let lower_prefixes = List.map String.lowercase_ascii heading_prefixes in
  let matches_h2 t =
    match strip_prefix ~prefix:"## " t with
    | Some h ->
        let lh = String.lowercase_ascii (trim h) in
        List.exists (fun p -> starts_with ~prefix:p lh) lower_prefixes
    | None -> false in
  let matches_bold t =
    let lt = String.lowercase_ascii t in
    List.exists (fun p -> lt = "**" ^ p ^ "**" || starts_with ~prefix:("**" ^ p ^ ":**") lt) lower_prefixes in
  let lines = split_lines body in
  let rec find = function
    | [] -> None
    | line :: rest ->
        let t = trim line in
        if matches_h2 t then collect_h2 [] rest
        else if matches_bold t then collect_bold [] rest
        else find rest
  and collect_h2 acc = function
    | [] -> finish acc
    | line :: _ when starts_with ~prefix:"## " (trim line) -> finish acc
    | line :: rest -> collect_h2 (line :: acc) rest
  and collect_bold acc = function
    | [] -> finish acc
    | line :: _ when starts_with ~prefix:"## " (trim line) -> finish acc
    | line :: _ when starts_with ~prefix:"**" (trim line) && acc <> [] -> finish acc
    | line :: rest -> collect_bold (line :: acc) rest
  and finish acc =
    let s = trim (String.concat "\n" (List.rev acc)) in
    if s = "" then None else Some s in
  find lines

let first_paragraph body =
  let lines = split_lines body in
  let rec skip_to_para in_fence = function
    | [] -> None
    | line :: rest ->
        let t = trim line in
        if starts_with ~prefix:"```" t then skip_to_para (not in_fence) rest
        else if in_fence then skip_to_para true rest
        else if t = "" || starts_with ~prefix:"#" t || t = "---" then skip_to_para false rest
        else collect_para [t] rest
  and collect_para acc = function
    | [] -> Some (String.concat " " (List.rev acc))
    | line :: rest ->
        let t = trim line in
        if t = "" || starts_with ~prefix:"#" t || starts_with ~prefix:"```" t then
          Some (String.concat " " (List.rev acc))
        else collect_para (t :: acc) rest in
  skip_to_para false lines

let extract_fenced_block text =
  let lines = split_lines text in
  let rec find = function
    | [] -> None
    | line :: rest ->
        if starts_with ~prefix:"```" (trim line) then collect [] rest
        else find rest
  and collect acc = function
    | [] -> None
    | line :: _ when starts_with ~prefix:"```" (trim line) ->
        let s = trim (String.concat "\n" (List.rev acc)) in
        if s = "" then None else Some s
    | line :: rest -> collect (line :: acc) rest in
  find lines

let extract_bullets text =
  let lines = split_lines text in
  let rec go in_fence acc = function
    | [] -> List.rev acc
    | line :: rest ->
        let t = trim line in
        if starts_with ~prefix:"```" t then go (not in_fence) acc rest
        else if in_fence then go true acc rest
        else if starts_with ~prefix:"- " t || starts_with ~prefix:"* " t then
          let item = trim (String.sub t 2 (String.length t - 2)) in
          let acc = if item <> "" then item :: acc else acc in
          go false acc rest
        else
          (* numbered list e.g. "1. foo" *)
          match String.index_opt t '.' with
          | Some i when i > 0 && i <= 3 &&
              String.for_all (fun c -> c >= '0' && c <= '9') (String.sub t 0 i) &&
              i + 1 < String.length t && t.[i + 1] = ' ' ->
              let item = trim (String.sub t (i + 2) (String.length t - i - 2)) in
              let acc = if item <> "" then item :: acc else acc in
              go false acc rest
          | _ -> go false acc rest in
  go false [] lines

let date_from_slug s =
  if String.length s >= 10 then
    let cand = String.sub s 0 10 in
    if Quest_spec.valid_date_yyyy_mm_dd cand then Some cand else None
  else None

let normalize_status = function
  | None -> None
  | Some s ->
      let l = String.lowercase_ascii (trim s) in
      let mapped = match l with
        | "archived" | "cancelled" | "abandoned" -> "canceled"
        | "complete" | "completed" | "done" | "merged" -> "landed"
        | "draft" | "open" -> "proposed"
        | other -> other in
      if Quest_spec.valid_status mapped then Some mapped else None

let normalize_bump = function
  | None -> "none"
  | Some s ->
      let l = String.lowercase_ascii (trim s) in
      if List.mem l Quest_spec.valid_bumps then l else "none"

let normalize_lane = function
  | None -> "standard"
  | Some s ->
      let l = String.lowercase_ascii (trim s) in
      if List.mem l Quest_spec.valid_lanes then l else "standard"

let parse_inline_list s =
  let t = trim s in
  let inner =
    let n = String.length t in
    if n >= 2 && t.[0] = '[' && t.[n - 1] = ']' then String.sub t 1 (n - 2)
    else t in
  String.split_on_char ',' inner
  |> List.map (fun x -> strip_quotes x |> trim)
  |> List.filter (fun x -> x <> "" && x <> "none" && x <> "null")

let parse_h2_entries body =
  let lines = split_lines body in
  let rec go cur_h cur_lines acc = function
    | [] ->
        let acc = match cur_h with
          | Some h -> (h, trim (String.concat "\n" (List.rev cur_lines))) :: acc
          | None -> acc in
        List.rev acc
    | line :: rest ->
        let t = trim line in
        if starts_with ~prefix:"## " t then
          let acc = match cur_h with
            | Some h -> (h, trim (String.concat "\n" (List.rev cur_lines))) :: acc
            | None -> acc in
          let h = trim (String.sub t 3 (String.length t - 3)) in
          go (Some h) [] acc rest
        else
          go cur_h (line :: cur_lines) acc rest in
  go None [] [] lines

(* ---------- Pure JSON converters ---------- *)

let str_list xs = `List (List.map (fun s -> `String s) xs)

let assoc_opt k = function
  | `Assoc fs -> List.assoc_opt k fs
  | _ -> None

let assoc_set k v = function
  | `Assoc fs ->
      let rec replace = function
        | [] -> [(k, v)]
        | (k', _) :: rest when k' = k -> (k, v) :: rest
        | pair :: rest -> pair :: replace rest in
      `Assoc (replace fs)
  | other -> other

let assoc_set_if_missing k v obj =
  match assoc_opt k obj with
  | None | Some `Null -> assoc_set k v obj
  | Some (`String s) when trim s = "" -> assoc_set k v obj
  | _ -> obj

let node_of_md ~id ~raw_md =
  let (fm, body) = parse_frontmatter raw_md in
  let short_node = match fm_get fm "node" with Some s -> s | None -> id in
  let title = match first_heading body with Some h -> h | None -> id in
  let kind_str = match fm_get fm "kind" with
    | Some k when Store.node_kind_of_string (String.lowercase_ascii k) <> None ->
        String.lowercase_ascii k
    | _ -> "code" in
  let lane = normalize_lane (fm_get fm "lane") in
  let raw_deps =
    match fm_get fm "depends_on" with
    | Some s -> parse_inline_list s
    | None -> (match fm_get fm "deps" with Some s -> parse_inline_list s | None -> []) in
  let deps =
    raw_deps
    |> List.filter_map (fun d ->
         let c = Store.canon_node_id d in
         if Store.valid_slug c && c <> Store.canon_node_id id then Some c else None) in
  let intent =
    match extract_section body ["tl;dr"; "tldr"; "intent"; "goal"; "summary"] with
    | Some s -> s
    | None -> (match first_paragraph body with Some p -> p | None -> title) in
  let output =
    match extract_section body ["output"; "outputs"; "files"; "deliverables"] with
    | Some s -> s
    | None -> "See legacy_markdown for historical node deliverables." in
  let acc_sec = extract_section body ["acceptance"; "acceptance gates"; "acceptance criteria"] in
  let objective =
    match extract_section body ["objective"] with
    | Some s -> s
    | None -> title in
  let prove_by =
    let from_sec =
      match extract_section body ["prove by"; "verification"; "checks"] with
      | Some s ->
          let bs = extract_bullets s in
          if bs <> [] then bs else [s]
      | None ->
          (match acc_sec with
           | Some s ->
               let bs = extract_bullets s in
               if bs <> [] then bs else [s]
           | None -> []) in
    if from_sec <> [] then from_sec
    else ["See legacy_markdown acceptance section (migrated from NODE.md)."] in
  let done_when =
    match extract_section body ["done when"; "done_when"] with
    | Some s -> s
    | None -> "Historical node migrated from NODE.md (see legacy_markdown)." in
  let trace =
    match acc_sec with
    | Some s -> (match extract_fenced_block s with Some blk -> split_lines blk | None -> [])
    | None -> [] in
  let target_field =
    match fm_get fm "target" with
    | Some t -> [("target", `String t)]
    | None ->
        if kind_str = "explore" then [("target", `String ("Explore " ^ title))] else [] in
  let max_iter_field =
    match fm_get fm "max_iterations" with
    | Some s ->
        (match int_of_string_opt s with
         | Some n when n >= 1 -> [("max_iterations", `Int n)]
         | _ -> [])
    | None -> [] in
  `Assoc ([
    ("id", `String id);
    ("node", `String short_node);
    ("title", `String title);
    ("kind", `String kind_str);
    ("lane", `String lane);
    ("depends_on", str_list deps);
    ("intent", `String intent);
    ("output", `String output);
    ("acceptance", `Assoc [
      ("objective", `String objective);
      ("prove_by", str_list prove_by);
      ("done_when", `String done_when);
      ("trace", str_list trace);
    ]);
    ("legacy_markdown", `String raw_md);
  ] @ target_field @ max_iter_field)

let node_stub ~id =
  `Assoc [
    ("id", `String id);
    ("node", `String id);
    ("title", `String id);
    ("kind", `String "code");
    ("lane", `String "standard");
    ("depends_on", `List []);
    ("intent", `String "Historical node record without NODE.md.");
    ("output", `String "Historical node record.");
    ("acceptance", `Assoc [
      ("objective", `String ("Historical node " ^ id));
      ("prove_by", `List [`String "Historical node migrated without NODE.md."]);
      ("done_when", `String "Historical node.");
      ("trace", `List []);
    ]);
  ]

let filter_valid_deps nodes =
  let valid_ids = Hashtbl.create (List.length nodes) in
  List.iter (fun n ->
    match assoc_opt "id" n with
    | Some (`String id) -> Hashtbl.replace valid_ids (Store.canon_node_id id) true
    | _ -> ()) nodes;
  (* Filter to existing node IDs and avoid cycles by keeping only deps that do not create cycles *)
  let adj = Hashtbl.create (List.length nodes) in
  List.map (fun n ->
    let id = match assoc_opt "id" n with Some (`String s) -> Store.canon_node_id s | _ -> "" in
    let raw_deps = match assoc_opt "depends_on" n with
      | Some (`List xs) ->
          List.filter_map (function `String s -> Some (Store.canon_node_id s) | _ -> None) xs
      | _ -> [] in
    let kept =
      List.filter (fun d ->
        d <> id
        && Hashtbl.mem valid_ids d
        && let cur_graph =
             Hashtbl.fold (fun k v acc -> (k, v) :: acc) adj [(id, [d])] in
           Store.dep_cycle_through cur_graph id = None) raw_deps in
    Hashtbl.replace adj id kept;
    assoc_set "depends_on" (str_list kept) n) nodes

let quest_of_md ~quest ~quest_md ~node_mds ~stub_node_ids =
  let (fm, body) = parse_frontmatter quest_md in
  let status = match normalize_status (fm_get fm "status") with
    | Some s -> s
    | None -> "landed" in
  let date_opt =
    match fm_get fm "date" with
    | Some d when Quest_spec.valid_date_yyyy_mm_dd d -> Some d
    | _ -> date_from_slug quest in
  let title = match first_heading body with Some h -> h | None -> quest in
  let tldr =
    match extract_section body ["tl;dr"; "tldr"; "summary"] with
    | Some s -> s
    | None -> (match first_paragraph body with Some p -> p | None -> title) in
  let bump = normalize_bump (fm_get fm "bump") in
  let goal_type = match fm_get fm "goal_type" with Some s -> s | None -> "default" in
  let home_repo = match fm_get fm "home_repo" with Some s -> s | None -> "" in
  let lifecycle_opt = match fm_get fm "lifecycle" with
    | Some s -> Backpack.lifecycle_of_string (String.lowercase_ascii s)
    | None -> None in
  let sorted_node_mds =
    List.sort (fun (a, _) (b, _) -> String.compare a b) node_mds in
  let seen = Hashtbl.create 16 in
  let nodes_from_md =
    List.map (fun (nid, md) ->
      let id = if Store.valid_slug nid && not (List.mem nid Store.reserved_slugs) then nid else slugify nid in
      Hashtbl.replace seen (Store.canon_node_id id) true;
      node_of_md ~id ~raw_md:md) sorted_node_mds in
  let extra_stubs =
    List.sort String.compare stub_node_ids
    |> List.filter_map (fun nid ->
         let id = if Store.valid_slug nid && not (List.mem nid Store.reserved_slugs) then nid else slugify nid in
         if Hashtbl.mem seen (Store.canon_node_id id) then None
         else (Hashtbl.replace seen (Store.canon_node_id id) true; Some (node_stub ~id))) in
  let raw_nodes = nodes_from_md @ extra_stubs in
  let nodes =
    if raw_nodes <> [] then filter_valid_deps raw_nodes
    else
      [ `Assoc [
          ("id", `String "node-legacy-1");
          ("node", `String "legacy.1");
          ("title", `String "legacy-archive");
          ("kind", `String "code");
          ("lane", `String "standard");
          ("depends_on", `List []);
          ("intent", `String "Historical pre-DAG quest migrated from QUEST.md.");
          ("output", `String "See chapters.shape.legacy_markdown.");
          ("acceptance", `Assoc [
            ("objective", `String ("Historical quest " ^ quest));
            ("prove_by", `List [`String "Historical quest archived in legacy_markdown."]);
            ("done_when", `String "Historical quest.");
            ("trace", `List []);
          ]);
        ] ] in
  let fields =
    [ ("version", `Int 1);
      ("quest", `String quest);
      ("status", `String status) ]
    @ (match date_opt with Some d -> [("date", `String d)] | None -> [])
    @ [ ("title", `String title);
        ("tldr", `String tldr);
        ("goal_type", `String goal_type);
        ("bump", `String bump) ]
    @ (if home_repo <> "" then [("home_repo", `String home_repo)] else [])
    @ (match lifecycle_opt with
       | Some lc -> [("lifecycle", `String (Backpack.lifecycle_to_string lc))]
       | None -> [])
    @ [ ("chapters", `Assoc [
          ("shape", `Assoc [
            ("legacy_markdown", `String quest_md);
          ]);
          ("nodes", `List nodes);
        ]) ] in
  `Assoc fields

let assoc_remove k = function
  | `Assoc fs -> `Assoc (List.filter (fun (k', _) -> k' <> k) fs)
  | other -> other

let upgrade_node_chapters node =
  match node with
  | `Assoc _ ->
      let design_opt =
        match assoc_opt "design" node with
        | Some (`String s) when trim s <> "" -> Some (trim s)
        | _ -> None in
      let pseudo_opt =
        match assoc_opt "pseudocode" node with
        | Some (`List xs) when xs <> [] -> Some (`List xs)
        | _ -> None in
      let has_flat_design = assoc_opt "design" node <> None in
      let has_flat_pseudo = assoc_opt "pseudocode" node <> None in
      if not has_flat_design && not has_flat_pseudo then (node, false)
      else
        let base_node = node |> assoc_remove "design" |> assoc_remove "pseudocode" in
        if design_opt = None && pseudo_opt = None then (base_node, true)
        else
          let ch = match assoc_opt "chapters" base_node with
            | Some (`Assoc _ as c) -> c
            | _ -> `Assoc [] in
          let ds = match assoc_opt "design" ch with
            | Some (`Assoc _ as d) -> d
            | _ -> `Assoc [] in
          let ds = match design_opt with
            | Some s -> assoc_set_if_missing "summary" (`String s) ds
            | None -> ds in
          let ds = match pseudo_opt with
            | Some p ->
                (match assoc_opt "pseudocode" ds with
                 | Some (`List (_ :: _)) -> ds
                 | _ -> assoc_set "pseudocode" p ds)
            | None -> ds in
          let ch' = assoc_set "design" ds ch in
          (assoc_set "chapters" ch' base_node, true)
  | other -> (other, false)

(* Pure idempotent upgrade (schema.1): moves top-level nodes[] into chapters.nodes[]
   and folds legacy flat node.design / node.pseudocode into node.chapters.design. *)
let upgrade_quest_chapters json =
  match json with
  | `Assoc _ ->
      let top_nodes_opt = assoc_opt "nodes" json in
      let ch = match assoc_opt "chapters" json with
        | Some (`Assoc _ as c) -> c
        | _ -> `Assoc [] in
      let (moved_top, raw_nodes_opt, base_root) =
        match top_nodes_opt, assoc_opt "nodes" ch with
        | Some (`List _ as l), None ->
            (true, Some l, assoc_remove "nodes" json)
        | Some _, Some (`List _ as l) ->
            (true, Some l, assoc_remove "nodes" json)
        | None, Some (`List _ as l) ->
            (false, Some l, json)
        | _ ->
            (false, None, json) in
      (match raw_nodes_opt with
       | Some (`List ns) ->
           let upgraded = List.map upgrade_node_chapters ns in
           let nodes_changed = List.exists snd upgraded in
           let ns' = List.map fst upgraded in
           if not moved_top && not nodes_changed then (json, false)
           else
             let ch' = assoc_set "nodes" (`List ns') ch in
             (assoc_set "chapters" ch' base_root, true)
       | _ -> (json, false))
  | other -> (other, false)

let merge_hybrid_quest ~existing ~quest_md ~node_mds =
  let (existing, _) = upgrade_quest_chapters existing in
  let obj = match quest_md with
    | None -> existing
    | Some md ->
        let (fm, _) = parse_frontmatter md in
        let o = match normalize_status (fm_get fm "status") with
          | Some s -> assoc_set_if_missing "status" (`String s) existing
          | None -> existing in
        let o = match fm_get fm "date" with
          | Some d when Quest_spec.valid_date_yyyy_mm_dd d ->
              assoc_set_if_missing "date" (`String d) o
          | _ ->
              (match assoc_opt "quest" o with
               | Some (`String q) ->
                   (match date_from_slug q with
                    | Some d -> assoc_set_if_missing "date" (`String d) o
                    | None -> o)
               | _ -> o) in
        let o = match fm_get fm "bump" with
          | Some b when List.mem (String.lowercase_ascii b) Quest_spec.valid_bumps ->
              assoc_set_if_missing "bump" (`String (String.lowercase_ascii b)) o
          | _ -> o in
        let o = match fm_get fm "home_repo" with
          | Some hr -> assoc_set_if_missing "home_repo" (`String hr) o
          | None -> o in
        (* Merge legacy_markdown into chapters.shape without touching existing fields *)
        let chapters = match assoc_opt "chapters" o with
          | Some (`Assoc _ as c) -> c
          | _ -> `Assoc [] in
        let shape = match assoc_opt "shape" chapters with
          | Some (`Assoc _ as sh) -> sh
          | _ -> `Assoc [] in
        let shape' = assoc_set_if_missing "legacy_markdown" (`String md) shape in
        let chapters' = assoc_set "shape" shape' chapters in
        assoc_set "chapters" chapters' o in
  if node_mds = [] then obj
  else
    let by_canon = Hashtbl.create (List.length node_mds) in
    List.iter (fun (nid, md) -> Hashtbl.replace by_canon (Store.canon_node_id nid) md) node_mds;
    let chapters = match assoc_opt "chapters" obj with
      | Some (`Assoc _ as c) -> c
      | _ -> `Assoc [] in
    match assoc_opt "nodes" chapters with
    | Some (`List ns) ->
        let ns' = List.map (fun n ->
          match assoc_opt "id" n with
          | Some (`String id) ->
              (match Hashtbl.find_opt by_canon (Store.canon_node_id id) with
               | Some md -> assoc_set_if_missing "legacy_markdown" (`String md) n
               | None -> n)
          | _ -> n) ns in
        assoc_set "chapters" (assoc_set "nodes" (`List ns') chapters) obj
    | _ -> obj

let log_of_md ~quest ~raw_md ~existing =
  match existing with
  | Some (`Assoc _ as ex) ->
      assoc_set_if_missing "legacy_markdown" (`String raw_md) ex
  | _ ->
      let entries =
        parse_h2_entries raw_md
        |> List.map (fun (h, b) -> `Assoc [("heading", `String h); ("body", `String b)]) in
      `Assoc [
        ("version", `Int 1);
        ("quest", `String quest);
        ("entries", `List entries);
        ("legacy_markdown", `String raw_md);
      ]

let feedback_of_md ~quest ~raw_md ~existing =
  match existing with
  | Some (`Assoc _ as ex) ->
      assoc_set_if_missing "legacy_markdown" (`String raw_md) ex
  | _ ->
      let (fm, _) = parse_frontmatter raw_md in
      let date =
        match fm_get fm "date" with
        | Some d when Quest_spec.valid_date_yyyy_mm_dd d -> d
        | _ -> (match date_from_slug quest with Some d -> d | None -> "1970-01-01") in
      `Assoc [
        ("version", `Int 1);
        ("quest", `String quest);
        ("date", `String date);
        ("legacy_markdown", `String raw_md);
      ]

let quest_icebox_of_md ~quest ~raw_md ~existing =
  match existing with
  | Some (`Assoc _ as ex) ->
      assoc_set_if_missing "legacy_markdown" (`String raw_md) ex
  | _ ->
      let (fm, body) = parse_frontmatter raw_md in
      let title = match first_heading body with Some h -> h | None -> quest in
      let status = match fm_get fm "status" with Some s -> s | None -> "promoted" in
      let date =
        match fm_get fm "date" with
        | Some d when Quest_spec.valid_date_yyyy_mm_dd d -> d
        | _ -> (match date_from_slug quest with Some d -> d | None -> "1970-01-01") in
      `Assoc [
        ("version", `Int 1);
        ("quest", `String quest);
        ("title", `String title);
        ("status", `String status);
        ("date", `String date);
        ("legacy_markdown", `String raw_md);
      ]

let icebox_entry_of_md ~slug ~raw_md ~existing =
  match existing with
  | Some (`Assoc _ as ex) ->
      assoc_set_if_missing "legacy_markdown" (`String raw_md) ex
  | _ ->
      let (fm, body) = parse_frontmatter raw_md in
      let title = match first_heading body with Some h -> h | None -> slug in
      let status = match fm_get fm "status" with Some s -> s | None -> "frozen" in
      let date =
        match fm_get fm "date" with
        | Some d when Quest_spec.valid_date_yyyy_mm_dd d -> d
        | _ -> (match date_from_slug slug with Some d -> d | None -> "1970-01-01") in
      let promoted = match fm_get fm "promoted" with
        | Some p when String.lowercase_ascii p <> "null" -> `String p
        | _ -> `Null in
      `Assoc [
        ("version", `Int 1);
        ("slug", `String slug);
        ("title", `String title);
        ("status", `String status);
        ("date", `String date);
        ("promoted", promoted);
        ("legacy_markdown", `String raw_md);
      ]

(* ---------- Root governance -> context.json (pure) ---------- *)

let detect_languages constraints_md =
  let lc = String.lowercase_ascii constraints_md in
  let has sub = Util.contains_sub lc sub in
  let mk name ext files shebang runs_in =
    `Assoc [
      ("name", `String name);
      ("ext", str_list ext);
      ("files", str_list files);
      ("shebang", str_list shebang);
      ("runs_in", str_list runs_in);
      ("libs", `List []);
    ] in
  let found =
    (if has "ocaml" then [mk "ocaml" [".ml"; ".mli"] ["dune"; "dune-project"] [] ["src/"; "libs/"; "house/"; "test/"]] else [])
    @ (if has "bash" || has "shell" then [mk "bash" [".sh"] [] ["#!/usr/bin/env bash"] ["scripts/"; "test/"]] else [])
    @ (if has "rust" then [mk "rust" [".rs"] ["Cargo.toml"] [] ["src/"]] else [])
    @ (if has "typescript" then [mk "typescript" [".ts"; ".tsx"] ["package.json"] [] ["src/"]] else [])
    @ (if has "go " || has "golang" then [mk "go" [".go"] ["go.mod"] [] ["cmd/"; "pkg/"]] else []) in
  if found <> [] then found
  else [mk "repo-default" [] [] [] []]

let extract_signoffs ~today constraints_md =
  (* Look for markdown table rows or bullet dates YYYY-MM-DD *)
  let lines = split_lines constraints_md in
  let date_re = Str.regexp "\\([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\\)" in
  let found =
    List.filter_map (fun line ->
      let t = trim line in
      if String.length t > 0 && t.[0] = '|' && not (starts_with ~prefix:"|---" t) &&
         not (starts_with ~prefix:"| ---" t) && Str.string_match (Str.regexp ".*20[0-9][0-9]-[0-9][0-9]-[0-9][0-9].*") t 0 then
        let cols =
          String.split_on_char '|' t
          |> List.map trim
          |> List.filter (fun c -> c <> "") in
        match cols with
        | d :: who :: words :: signed :: _ when Quest_spec.valid_date_yyyy_mm_dd d ->
            Some (`Assoc [
              ("date", `String d);
              ("who", `String (if who <> "" then who else "owner"));
              ("owner_words", `String (if words <> "" then words else "Owner sign-off"));
              ("signed", `String (if signed <> "" then signed else "stack"));
            ])
        | _ -> None
      else None) lines in
  if found <> [] then found
  else
    let fallback_date =
      try
        ignore (Str.search_forward date_re constraints_md 0);
        let d = Str.matched_group 1 constraints_md in
        if Quest_spec.valid_date_yyyy_mm_dd d then d else today
      with Not_found -> today in
    [ `Assoc [
        ("date", `String fallback_date);
        ("who", `String "owner");
        ("owner_words", `String "Migrated legacy CONSTRAINTS.md baseline into context.json");
        ("signed", `String "legacy CONSTRAINTS.md stack");
      ] ]

let extract_grading_rules grading_md =
  let bullets = extract_bullets grading_md in
  let rules =
    List.mapi (fun i text ->
      let id = Printf.sprintf "grading-rule-%d" (i + 1) in
      `Assoc [
        ("id", `String id);
        ("severity", `String "major");
        ("scope", `String "grade");
        ("enforcement", `String "grader");
        ("text", `String text);
      ]) bullets in
  if rules <> [] then rules
  else
    [ `Assoc [
        ("id", `String "grading-baseline");
        ("severity", `String "major");
        ("scope", `String "grade");
        ("enforcement", `String "grader");
        ("text", `String "Follow the repository grading gate and severity policy in legacy_markdown.");
      ] ]

let context_of_legacy_root ~repo ~default_gate ~today
    ~constraints_md ~grading_md ~context_md ~concepts_json =
  let summary =
    match concepts_json with
    | Some cj ->
        (match assoc_opt "summary" cj with
         | Some (`String s) when trim s <> "" -> trim s
         | _ -> "Repository governance book migrated from legacy markdown.")
    | None ->
        (match constraints_md with
         | Some md ->
             (match first_paragraph md with
              | Some p -> p
              | None -> "Repository governance book migrated from legacy markdown.")
         | None -> "Repository governance book migrated from legacy markdown.") in
  let terms_chapter =
    match concepts_json with
    | Some (`Assoc fs) ->
        let kept =
          List.filter (fun (k, _) -> k = "terms" || k = "namespaces" || k = "invariants") fs in
        let has_terms = match List.assoc_opt "terms" kept with
          | Some (`List (_ :: _)) -> true | _ -> false in
        if has_terms then `Assoc kept
        else
          `Assoc ([
            ("terms", `List [
              `Assoc [
                ("name", `String repo);
                ("definition", `String summary);
              ]
            ]);
          ] @ List.filter (fun (k, _) -> k <> "terms") kept)
    | _ ->
        `Assoc [
          ("terms", `List [
            `Assoc [
              ("name", `String repo);
              ("definition", `String summary);
            ]
          ]);
          ("namespaces", `List []);
          ("invariants", `List []);
        ] in
  let constraints_text = Option.value ~default:"" constraints_md in
  let rules_chapter =
    `Assoc ([
      ("languages", `List (detect_languages constraints_text));
      ("data", `Assoc [("ext", `List [`String ".json"; `String ".yaml"; `String ".md"]); ("files", `List [])]);
      ("surfaces", `Assoc [
        ("bp3_cli", `List []);
        ("skills", `String "");
        ("driven_harnesses", `List []);
        ("forbidden_without_signoff", `List []);
      ]);
      ("rules", `List []);
      ("signoffs", `List (extract_signoffs ~today constraints_text));
    ] @ (match constraints_md with Some md -> [("legacy_markdown", `String md)] | None -> [])) in
  let grading_field = match grading_md with
    | None -> []
    | Some gmd ->
        let title = match first_heading gmd with Some h -> h | None -> "Grading gate" in
        let gate_cmd = match extract_fenced_block gmd with
          | Some cmd when trim cmd <> "" -> trim cmd
          | _ -> if trim default_gate <> "" then trim default_gate else "make check-full" in
        let notes = match first_paragraph gmd with Some p -> p | None -> "" in
        [ ("grading", `Assoc [
            ("title", `String title);
            ("gate", `Assoc [("command", `String gate_cmd); ("notes", `String notes)]);
            ("severity_policy", `Assoc [
              ("needs_fix_on", str_list ["critical"; "major"]);
              ("ship_with_followups_on", str_list ["minor"]);
              ("deterministic_first", `String "Run the deterministic gate before reviewing prose.");
              ("docs_only_commits", `String "Run repo lint/format checks on docs-only commits.");
            ]);
            ("rules", `List (extract_grading_rules gmd));
            ("legacy_markdown", `String gmd);
          ]) ] in
  let claims_field = match context_md with
    | None -> []
    | Some cmd ->
        [ ("claims", `Assoc [
            ("refresh_days", `Int 90);
            ("dossier", `String "");
            ("claims", `List []);
            ("lessons", `List []);
            ("legacy_markdown", `String cmd);
          ]) ] in
  let doc = `Assoc [
    ("version", `Int 1);
    ("repo", `String repo);
    ("summary", `String summary);
    ("chapters", `Assoc (
      [ ("terms", terms_chapter); ("rules", rules_chapter) ]
      @ grading_field @ claims_field));
  ] in
  match Context_spec.parse_json ~expected_repo:repo doc with
  | Ok _ -> Ok doc
  | Error errs -> Error errs

(* Rewrite docs/icebox/<slug>.md -> docs/icebox/<slug>.json in a parsed map.json
   whenever the target .json exists (or is scheduled for conversion). *)
let rewrite_map_icebox_paths ~icebox_exists json =
  let rewritten = ref 0 in
  let rewrite_path = function
    | `String p when String.starts_with ~prefix:(Layout.icebox_dir ^ "/") p
                     && Filename.check_suffix p ".md" ->
        let json_p = Filename.chop_suffix p ".md" ^ ".json" in
        if icebox_exists json_p then begin
          incr rewritten;
          `String json_p
        end else `String p
    | other -> other in
  let rewrite_quest = function
    | `Assoc qfs ->
        let qfs' =
          List.map (fun (k, v) ->
            match k, v with
            | "icebox", `List ps -> ("icebox", `List (List.map rewrite_path ps))
            | _ -> (k, v)) qfs in
        `Assoc qfs'
    | other -> other in
  let out = match json with
    | `Assoc fs ->
        let fs' =
          List.map (fun (k, v) ->
            match k, v with
            | "quests", `List qs -> ("quests", `List (List.map rewrite_quest qs))
            | _ -> (k, v)) fs in
        `Assoc fs'
    | other -> other in
  (out, !rewritten)

(* ---------- Filesystem / repo runner (I/O) ---------- *)

type counts = {
  mutable quests_converted : int;
  mutable quests_merged : int;
  mutable quests_upgraded : int;
  mutable quests_unchanged : int;
  mutable logs_converted : int;
  mutable feedbacks_converted : int;
  mutable quest_iceboxes_converted : int;
  mutable icebox_entries_converted : int;
  mutable maps_updated : int;
  mutable root_context_converted : int;
  mutable files_written : int;
  mutable files_deleted : int;
}

let empty_counts () = {
  quests_converted = 0; quests_merged = 0; quests_upgraded = 0; quests_unchanged = 0;
  logs_converted = 0; feedbacks_converted = 0; quest_iceboxes_converted = 0;
  icebox_entries_converted = 0; maps_updated = 0; root_context_converted = 0;
  files_written = 0; files_deleted = 0;
}

let read_file_opt path =
  if Sys.file_exists path && not (Sys.is_directory path) then
    let ic = open_in_bin path in
    let n = in_channel_length ic in
    let s = really_input_string ic n in
    close_in ic;
    Some s
  else None

let sorted_entries dir =
  if Sys.file_exists dir && Sys.is_directory dir then
    Sys.readdir dir |> Array.to_list |> List.sort String.compare
  else []

let pretty_json j = Yojson.Safe.pretty_to_string j ^ "\n"

let write_if_changed ~dry_run ~counts ~actions path json =
  let content = pretty_json json in
  let changed = match read_file_opt path with
    | Some existing -> existing <> content
    | None -> true in
  if changed then begin
    counts.files_written <- counts.files_written + 1;
    actions := (`Assoc [("op", `String (if dry_run then "would_write" else "write")); ("path", `String path)]) :: !actions;
    if not dry_run then Util.write_file_atomic path content
  end;
  changed

let delete_if_flag ~dry_run ~delete_md ~counts ~actions path =
  if delete_md && Sys.file_exists path && not (Sys.is_directory path) then begin
    counts.files_deleted <- counts.files_deleted + 1;
    actions := (`Assoc [("op", `String (if dry_run then "would_delete" else "delete")); ("path", `String path)]) :: !actions;
    if not dry_run then Sys.remove path
  end

let rmdir_if_empty ~dry_run dir =
  if (not dry_run) && Sys.file_exists dir && Sys.is_directory dir then
    if Array.length (Sys.readdir dir) = 0 then
      (try Unix.rmdir dir with _ -> ())

let today_ymd () =
  let tm = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday

let migrate_repo ~repo_root ~dry_run ~delete_md ~include_root =
  let root = Layout.strip_trailing_slashes repo_root in
  let counts = empty_counts () in
  let actions = ref [] in
  let errors = ref [] in
  (* 1. Quests under docs/quests/<q>/ *)
  let quests_dir = Filename.concat root Layout.quests_root in
  List.iter (fun q ->
    let qdir = Filename.concat quests_dir q in
    if Sys.is_directory qdir then begin
      let q_json_path = Filename.concat qdir Layout.quest_json_file in
      let q_md_path = Filename.concat qdir "QUEST.md" in
      let q_md_opt = read_file_opt q_md_path in
      let nodes_dir = Filename.concat qdir Layout.nodes_dir in
      let node_mds = ref [] in
      let stub_ids = ref [] in
      let node_md_paths = ref [] in
      List.iter (fun nid ->
        let ndir = Filename.concat nodes_dir nid in
        if Sys.is_directory ndir then begin
          let nmd_path = Filename.concat ndir "NODE.md" in
          match read_file_opt nmd_path with
          | Some raw ->
              node_mds := (nid, raw) :: !node_mds;
              node_md_paths := (ndir, nmd_path) :: !node_md_paths
          | None -> stub_ids := nid :: !stub_ids
        end) (sorted_entries nodes_dir);
      let node_mds_list = List.rev !node_mds in
      let stub_ids_list = List.rev !stub_ids in
      (* Convert or merge quest.json *)
      (match read_file_opt q_json_path with
       | Some existing_raw ->
           if q_md_opt <> None || node_mds_list <> [] then begin
             match (try Ok (Yojson.Safe.from_string existing_raw) with Yojson.Json_error m -> Error m) with
             | Error msg ->
                 errors := (q_json_path ^ ": invalid JSON: " ^ msg) :: !errors
             | Ok existing ->
                 let merged = merge_hybrid_quest ~existing ~quest_md:q_md_opt ~node_mds:node_mds_list in
                 (match Quest_spec.parse_json merged with
                  | Error es ->
                      errors := (q_json_path ^ ": " ^ String.concat "; " es) :: !errors
                  | Ok _ ->
                      let changed = write_if_changed ~dry_run ~counts ~actions q_json_path merged in
                      if changed then counts.quests_merged <- counts.quests_merged + 1
                      else counts.quests_unchanged <- counts.quests_unchanged + 1;
                      if q_md_opt <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions q_md_path;
                      List.iter (fun (ndir, p) ->
                        delete_if_flag ~dry_run ~delete_md ~counts ~actions p;
                        if delete_md then rmdir_if_empty ~dry_run ndir) !node_md_paths;
                      if delete_md then rmdir_if_empty ~dry_run nodes_dir)
           end else begin
             match (try Ok (Yojson.Safe.from_string existing_raw) with Yojson.Json_error m -> Error m) with
             | Error msg ->
                 errors := (q_json_path ^ ": invalid JSON: " ^ msg) :: !errors
             | Ok existing ->
                 let (upgraded, did_upgrade) = upgrade_quest_chapters existing in
                 if did_upgrade then
                   (match Quest_spec.parse_json upgraded with
                    | Error es ->
                        errors := (q_json_path ^ ": " ^ String.concat "; " es) :: !errors
                    | Ok _ ->
                        if write_if_changed ~dry_run ~counts ~actions q_json_path upgraded then
                          counts.quests_upgraded <- counts.quests_upgraded + 1
                        else
                          counts.quests_unchanged <- counts.quests_unchanged + 1)
                 else
                   counts.quests_unchanged <- counts.quests_unchanged + 1
           end
       | None ->
           let has_md_input = q_md_opt <> None || node_mds_list <> [] in
           if has_md_input then begin
             let q_md = Option.value ~default:"" q_md_opt in
             let doc = quest_of_md ~quest:q ~quest_md:q_md ~node_mds:node_mds_list ~stub_node_ids:stub_ids_list in
             match Quest_spec.parse_json doc with
             | Error es ->
                 errors := (q_json_path ^ ": " ^ String.concat "; " es) :: !errors
             | Ok _ ->
                 ignore (write_if_changed ~dry_run ~counts ~actions q_json_path doc);
                 counts.quests_converted <- counts.quests_converted + 1;
                 if q_md_opt <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions q_md_path;
                 List.iter (fun (ndir, p) ->
                   delete_if_flag ~dry_run ~delete_md ~counts ~actions p;
                   if delete_md then rmdir_if_empty ~dry_run ndir) !node_md_paths;
                 if delete_md then rmdir_if_empty ~dry_run nodes_dir
           end);
      (* LOG.md -> log.json *)
      let log_md_path = Filename.concat qdir "LOG.md" in
      (match read_file_opt log_md_path with
       | Some raw ->
           let log_json_path = Filename.concat qdir Layout.log_json_file in
           let existing = Option.bind (read_file_opt log_json_path) (fun s ->
             try Some (Yojson.Safe.from_string s) with _ -> None) in
           let doc = log_of_md ~quest:q ~raw_md:raw ~existing in
           if write_if_changed ~dry_run ~counts ~actions log_json_path doc then
             counts.logs_converted <- counts.logs_converted + 1;
           delete_if_flag ~dry_run ~delete_md ~counts ~actions log_md_path
       | None -> ());
      (* FEEDBACK.md -> feedback.json *)
      let fb_md_path = Filename.concat qdir "FEEDBACK.md" in
      (match read_file_opt fb_md_path with
       | Some raw ->
           let fb_json_path = Filename.concat qdir Layout.feedback_json_file in
           let existing = Option.bind (read_file_opt fb_json_path) (fun s ->
             try Some (Yojson.Safe.from_string s) with _ -> None) in
           let doc = feedback_of_md ~quest:q ~raw_md:raw ~existing in
           if write_if_changed ~dry_run ~counts ~actions fb_json_path doc then
             counts.feedbacks_converted <- counts.feedbacks_converted + 1;
           delete_if_flag ~dry_run ~delete_md ~counts ~actions fb_md_path
       | None -> ());
      (* ICEBOX.md -> icebox.json *)
      let ib_md_path = Filename.concat qdir "ICEBOX.md" in
      (match read_file_opt ib_md_path with
       | Some raw ->
           let ib_json_path = Filename.concat qdir Layout.icebox_json_file in
           let existing = Option.bind (read_file_opt ib_json_path) (fun s ->
             try Some (Yojson.Safe.from_string s) with _ -> None) in
           let doc = quest_icebox_of_md ~quest:q ~raw_md:raw ~existing in
           if write_if_changed ~dry_run ~counts ~actions ib_json_path doc then
             counts.quest_iceboxes_converted <- counts.quest_iceboxes_converted + 1;
           delete_if_flag ~dry_run ~delete_md ~counts ~actions ib_md_path
       | None -> ())
    end) (sorted_entries quests_dir);
  (* 2. docs/icebox/*.md -> docs/icebox/*.json (excluding README.md) *)
  let icebox_dir = Filename.concat root Layout.icebox_dir in
  let converted_icebox_rel = ref [] in
  List.iter (fun fname ->
    if Filename.check_suffix fname ".md" && String.lowercase_ascii fname <> "readme.md" then begin
      let md_path = Filename.concat icebox_dir fname in
      match read_file_opt md_path with
      | Some raw ->
          let slug = Filename.chop_suffix fname ".md" in
          let json_path = Filename.concat icebox_dir (slug ^ ".json") in
          converted_icebox_rel := (Layout.icebox_dir ^ "/" ^ slug ^ ".json") :: !converted_icebox_rel;
          let existing = Option.bind (read_file_opt json_path) (fun s ->
            try Some (Yojson.Safe.from_string s) with _ -> None) in
          let doc = icebox_entry_of_md ~slug ~raw_md:raw ~existing in
          if write_if_changed ~dry_run ~counts ~actions json_path doc then
            counts.icebox_entries_converted <- counts.icebox_entries_converted + 1;
          delete_if_flag ~dry_run ~delete_md ~counts ~actions md_path
      | None -> ()
    end) (sorted_entries icebox_dir);
  (* 2b. Rewrite docs/maps/*/map.json icebox[] .md -> .json pointers when target .json exists *)
  let maps_dir = Filename.concat root Layout.maps_dir in
  let icebox_exists rel =
    List.mem rel !converted_icebox_rel || Sys.file_exists (Filename.concat root rel) in
  List.iter (fun slug ->
    let mdir = Filename.concat maps_dir slug in
    if Sys.is_directory mdir then begin
      let mpath = Filename.concat mdir Layout.map_file in
      match read_file_opt mpath with
      | Some raw ->
          (match (try Some (Yojson.Safe.from_string raw) with _ -> None) with
           | Some mj ->
               let (mj', n_rewritten) = rewrite_map_icebox_paths ~icebox_exists mj in
               if n_rewritten > 0 && write_if_changed ~dry_run ~counts ~actions mpath mj' then
                 counts.maps_updated <- counts.maps_updated + 1
           | None -> ())
      | None -> ()
    end) (sorted_entries maps_dir);
  (* 3. Optional root governance (--include-root) -> context.json *)
  if include_root then begin
    let ctx_path = Filename.concat root Layout.repo_context_file in
    let constraints_path = Filename.concat root "CONSTRAINTS.md" in
    let grading_path = Filename.concat root "GRADING.md" in
    let context_md_path = Filename.concat root "CONTEXT.md" in
    let concepts_path = Filename.concat root "docs/concepts.json" in
    let constraints_md = read_file_opt constraints_path in
    let grading_md = read_file_opt grading_path in
    let context_md = read_file_opt context_md_path in
    let concepts_json =
      Option.bind (read_file_opt concepts_path) (fun s ->
        try Some (Yojson.Safe.from_string s) with _ -> None) in
    let has_any_legacy =
      constraints_md <> None || grading_md <> None || context_md <> None || concepts_json <> None in
    if has_any_legacy then begin
      let (repo, default_gate) =
        match Backpack.load_opt root with
        | Ok (Some bp) -> (bp.repo, Option.value ~default:"make check-full" bp.execution_gate)
        | _ -> (Filename.basename (try Unix.realpath root with _ -> root), "make check-full") in
      if not (Sys.file_exists ctx_path) then begin
        match context_of_legacy_root ~repo ~default_gate ~today:(today_ymd ())
                ~constraints_md ~grading_md ~context_md ~concepts_json with
        | Error es ->
            errors := (ctx_path ^ ": " ^ String.concat "; " es) :: !errors
        | Ok doc ->
            if write_if_changed ~dry_run ~counts ~actions ctx_path doc then
              counts.root_context_converted <- counts.root_context_converted + 1;
            if constraints_md <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions constraints_path;
            if grading_md <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions grading_path;
            if context_md <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions context_md_path;
            if concepts_json <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions concepts_path
      end else if delete_md then begin
        (* Two-step flow: context.json already exists; verify it before deleting legacy root files *)
        match read_file_opt ctx_path with
        | Some raw ->
            (match Context_spec.parse_string ~expected_repo:repo raw with
             | Ok _ ->
                 if constraints_md <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions constraints_path;
                 if grading_md <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions grading_path;
                 if context_md <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions context_md_path;
                 if concepts_json <> None then delete_if_flag ~dry_run ~delete_md ~counts ~actions concepts_path
             | Error es ->
                 errors := (ctx_path ^ ": existing context.json invalid, refusing delete: " ^ String.concat "; " es) :: !errors)
        | None -> ()
      end
    end
  end;
  let ok = !errors = [] in
  `Assoc [
    ("ok", `Bool ok);
    ("repo_root", `String root);
    ("dry_run", `Bool dry_run);
    ("delete_md", `Bool delete_md);
    ("include_root", `Bool include_root);
    ("counts", `Assoc [
      ("quests_converted", `Int counts.quests_converted);
      ("quests_merged", `Int counts.quests_merged);
      ("quests_upgraded", `Int counts.quests_upgraded);
      ("quests_unchanged", `Int counts.quests_unchanged);
      ("logs_converted", `Int counts.logs_converted);
      ("feedbacks_converted", `Int counts.feedbacks_converted);
      ("quest_iceboxes_converted", `Int counts.quest_iceboxes_converted);
      ("icebox_entries_converted", `Int counts.icebox_entries_converted);
      ("maps_updated", `Int counts.maps_updated);
      ("root_context_converted", `Int counts.root_context_converted);
      ("files_written", `Int counts.files_written);
      ("files_deleted", `Int counts.files_deleted);
    ]);
    ("errors", str_list (List.rev !errors));
    ("actions", `List (List.rev !actions));
  ]
