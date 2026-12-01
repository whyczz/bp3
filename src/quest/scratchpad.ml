(* scratchpad — pure quest-scoped structured JSONL scratchpad core
   (2026-11-30-quest-scratchpad core.1, Ticket #13).
   Zero I/O, zero git calls: typed entry codec, latest-wins key folding,
   id-targeted resolution, filtering, active gotcha extraction, and
   JSON / compact-Markdown rendering. *)

type kind = Fact | Gotcha | Handoff | Todo | Decision

let valid_kinds = [ "fact"; "gotcha"; "handoff"; "todo"; "decision" ]

let kind_to_string = function
  | Fact -> "fact"
  | Gotcha -> "gotcha"
  | Handoff -> "handoff"
  | Todo -> "todo"
  | Decision -> "decision"

let kind_of_string = function
  | "fact" -> Some Fact
  | "gotcha" -> Some Gotcha
  | "handoff" -> Some Handoff
  | "todo" -> Some Todo
  | "decision" -> Some Decision
  | _ -> None

type entry = {
  id : string;
  ts : string;
  node : string;
  author : string;
  kind : kind;
  key : string option;
  body : string;
  refs : string list;
  active : bool;
  resolved_at : string option;
  resolution : string option;
  resolves_id : string option;
}

let opt_str_json = function
  | None -> `Null
  | Some s -> `String s

let entry_to_json e =
  let base = [
    ("id", `String e.id);
    ("ts", `String e.ts);
    ("node", `String e.node);
    ("author", `String e.author);
    ("kind", `String (kind_to_string e.kind));
    ("key", opt_str_json e.key);
    ("body", `String e.body);
    ("refs", `List (List.map (fun r -> `String r) e.refs));
    ("active", `Bool e.active);
  ] in
  let extra =
    (match e.resolved_at with Some r -> [ ("resolved_at", `String r) ] | None -> [])
    @ (match e.resolution with Some r -> [ ("resolution", `String r) ] | None -> [])
    @ (match e.resolves_id with Some r -> [ ("resolves_id", `String r) ] | None -> []) in
  `Assoc (base @ extra)

let assoc_opt k = function
  | `Assoc fs -> List.assoc_opt k fs
  | _ -> None

let str_field k j =
  match assoc_opt k j with
  | Some (`String s) -> s
  | _ -> ""

let str_opt_field k j =
  match assoc_opt k j with
  | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
  | _ -> None

let refs_field j =
  match assoc_opt "refs" j with
  | Some (`List xs) ->
      List.filter_map (function
        | `String s when String.trim s <> "" -> Some (String.trim s)
        | _ -> None) xs
  | _ -> []

let entry_of_json j =
  match j with
  | `Assoc _ ->
      let id = String.trim (str_field "id" j) in
      let body = String.trim (str_field "body" j) in
      let kind_opt = kind_of_string (str_field "kind" j) in
      let active = match assoc_opt "active" j with Some (`Bool b) -> b | _ -> true in
      (match id, body, kind_opt with
       | "", _, _ | _, "", _ | _, _, None -> None
       | _, _, Some kind ->
           Some {
             id;
             ts = str_field "ts" j;
             node = str_field "node" j;
             author = str_field "author" j;
             kind;
             key = str_opt_field "key" j;
             body;
             refs = refs_field j;
             active;
             resolved_at = str_opt_field "resolved_at" j;
             resolution = str_opt_field "resolution" j;
             resolves_id = str_opt_field "resolves_id" j;
           })
  | _ -> None

let serialize_line e = Yojson.Safe.to_string (entry_to_json e) ^ "\n"

let parse_jsonl text =
  String.split_on_char '\n' text
  |> List.filter_map (fun raw ->
         let line = String.trim raw in
         if line = "" then None
         else
           match (try Some (Yojson.Safe.from_string line) with _ -> None) with
           | Some j -> entry_of_json j
           | None -> None)

let sp_num_of_id id =
  if String.starts_with ~prefix:"sp-" id then
    int_of_string_opt (String.sub id 3 (String.length id - 3))
  else None

let next_id entries =
  let max_n =
    List.fold_left (fun acc e ->
        match sp_num_of_id e.id with
        | Some n when n > acc -> n
        | _ -> acc) (List.length entries) entries in
  Printf.sprintf "sp-%d" (max_n + 1)

(* Latest-wins fold preserving initial chronological slot order.
   Keyed entries supersede the earlier slot with the same key;
   unkeyed resolution lines (resolves_id = Some target_id) update
   that unkeyed slot in place. *)
let fold raw =
  let slots : entry array ref = ref [||] in
  let len = ref 0 in
  let by_key : (string, int) Hashtbl.t = Hashtbl.create 16 in
  let by_id : (string, int) Hashtbl.t = Hashtbl.create 32 in
  let ensure_cap n =
    let cur = Array.length !slots in
    if n > cur then begin
      let next_cap = max (max 8 (cur * 2)) n in
      let dummy =
        if cur > 0 then !slots.(0)
        else { id = ""; ts = ""; node = ""; author = ""; kind = Fact; key = None;
               body = ""; refs = []; active = true; resolved_at = None;
               resolution = None; resolves_id = None } in
      let arr = Array.make next_cap dummy in
      Array.blit !slots 0 arr 0 !len;
      slots := arr
    end in
  let append e =
    let idx = !len in
    ensure_cap (idx + 1);
    !slots.(idx) <- e;
    len := idx + 1;
    idx in
  List.iter (fun e ->
      match e.key with
      | Some k when Hashtbl.mem by_key k ->
          let idx = Hashtbl.find by_key k in
          !slots.(idx) <- e;
          Hashtbl.replace by_id e.id idx
      | _ ->
          (match e.resolves_id with
           | Some tid when Hashtbl.mem by_id tid ->
               let idx = Hashtbl.find by_id tid in
               !slots.(idx) <- e;
               Hashtbl.replace by_id e.id idx
           | _ ->
               let idx = append e in
               Hashtbl.replace by_id e.id idx;
               (match e.key with Some k -> Hashtbl.replace by_key k idx | None -> ()))) raw;
  List.init !len (fun i -> !slots.(i))

let resolve_target ~entries ~key ~id ~ts ~author ~reason =
  let folded = fold entries in
  let matched =
    match key, id with
    | Some k, None ->
        List.find_opt (fun e -> e.key = Some k) folded
    | None, Some target_id ->
        List.find_opt (fun e -> e.id = target_id || e.resolves_id = Some target_id) folded
    | _ -> None in
  match matched with
  | None ->
      let label = match key, id with
        | Some k, None -> "key " ^ k
        | None, Some i -> "id " ^ i
        | _ -> "target" in
      Error ("scratchpad entry not found for " ^ label)
  | Some prev ->
      let res = match reason with
        | Some r when String.trim r <> "" -> Some (String.trim r)
        | _ -> None in
      let resolves_id = match prev.key with
        | Some _ -> None
        | None -> Some (Option.value prev.resolves_id ~default:prev.id) in
      Ok {
        id = next_id entries;
        ts;
        node = prev.node;
        author;
        kind = prev.kind;
        key = prev.key;
        body = prev.body;
        refs = prev.refs;
        active = false;
        resolved_at = Some ts;
        resolution = res;
        resolves_id;
      }

let norm_node n =
  let t = String.trim n in
  if t = "" then "" else Store.canon_node_id t

let filter ?active ?node ?kind entries =
  let want_node = Option.map norm_node node in
  List.filter (fun e ->
      let ok_a = match active with None -> true | Some a -> e.active = a in
      let ok_n = match want_node with
        | None -> true
        | Some n -> norm_node e.node = n in
      let ok_k = match kind with None -> true | Some k -> e.kind = k in
      ok_a && ok_n && ok_k) entries

let active_gotchas entries =
  entries |> fold |> filter ~active:true ~kind:Gotcha

(* Parse a JSON object supplied to `scratchpad add --json`. *)
type add_spec = {
  as_kind : kind;
  as_node : string;
  as_key : string option;
  as_body : string;
  as_refs : string list;
  as_author : string option;
}

let parse_add_json raw =
  match (try Ok (Yojson.Safe.from_string raw) with Yojson.Json_error m -> Error ("invalid JSON: " ^ m)) with
  | Error _ as err -> err
  | Ok (`Assoc _ as j) ->
      let body = String.trim (str_field "body" j) in
      if body = "" then Error "JSON object requires non-empty string field \"body\""
      else
        let kind_res = match assoc_opt "kind" j with
          | None | Some `Null -> Ok Fact
          | Some (`String s) ->
              (match kind_of_string s with
               | Some k -> Ok k
               | None -> Error ("invalid kind: " ^ s ^ " (expected fact|gotcha|handoff|todo|decision)"))
          | Some _ -> Error "field \"kind\" must be a string" in
        let refs_res = match assoc_opt "refs" j with
          | None | Some `Null -> Ok []
          | Some (`List xs) ->
              let rec go acc = function
                | [] -> Ok (List.rev acc)
                | `String s :: rest ->
                    let t = String.trim s in
                    go (if t = "" then acc else t :: acc) rest
                | _ :: _ -> Error "field \"refs\" must be an array of strings" in
              go [] xs
          | Some _ -> Error "field \"refs\" must be an array of strings" in
        (match kind_res, refs_res with
         | Error e, _ | _, Error e -> Error e
         | Ok as_kind, Ok as_refs ->
             let as_node = norm_node (str_field "node" j) in
             let as_key = str_opt_field "key" j in
             let as_author = str_opt_field "author" j in
             Ok { as_kind; as_node; as_key; as_body = body; as_refs; as_author })
  | Ok _ -> Error "expected a JSON object for --json"

let read_to_json ~quest ~entries =
  let active_count = List.length (List.filter (fun e -> e.active) entries) in
  `Assoc [
    ("ok", `Bool true);
    ("quest", `String quest);
    ("count", `Int (List.length entries));
    ("active_count", `Int active_count);
    ("entries", `List (List.map entry_to_json entries));
  ]

let read_to_md ~quest ~entries =
  let header = Printf.sprintf "# Scratchpad: %s\n\n" quest in
  if entries = [] then header ^ "_No scratchpad entries._\n"
  else
    let fmt_entry e =
      let meta =
        [ e.id ]
        @ (match e.key with Some k -> [ "key=" ^ k ] | None -> [])
        @ (if e.node <> "" then [ "node=" ^ e.node ] else [])
        @ (if e.active then [] else [ "resolved" ]) in
      let refs_s =
        if e.refs = [] then ""
        else " _(refs: " ^ String.concat ", " e.refs ^ ")_" in
      let res_s = match e.active, e.resolution with
        | false, Some r -> " — resolution: " ^ r
        | _ -> "" in
      Printf.sprintf "- **[%s]** (%s): %s%s%s"
        (kind_to_string e.kind) (String.concat ", " meta) e.body refs_s res_s in
    header ^ String.concat "\n" (List.map fmt_entry entries) ^ "\n"
