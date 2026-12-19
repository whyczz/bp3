(* Practice IDs belong to the catalog, not to a wording or a pack version. *)
open Syntax.Result_syntax

type kind = Coding | Testing | Profiling | Reference

type entry = {
  id : string;
  kind : kind;
  summary : string;
  example : string;
  counterexample : string;
  rationale : string;
  reference : string;
  probe : string;
}

type pack = { id : string; version : int; entries : entry list }
type row = { pack_id : string; version : int; entry : entry }

module By_id = Map.Make (String)

type catalog = { versions : int By_id.t; rows : row By_id.t }

let valid_id id =
  let alnum = function 'a' .. 'z' | '0' .. '9' -> true | _ -> false in
  String.split_on_char '-' id
  |> List.for_all (fun part -> part <> "" && String.for_all alnum part)

(* Unicode White_Space, including nonbreaking and ideographic spaces. *)
let whitespace = function
  | 0x20 | 0x85 | 0xa0 | 0x1680 | 0x2028 | 0x2029 | 0x202f | 0x205f | 0x3000 -> true
  | n -> (0x09 <= n && n <= 0x0d) || (0x2000 <= n && n <= 0x200a)

let blank text =
  let rec loop i =
    if i = String.length text then true
    else
      let d = String.get_utf_8_uchar text i in
      whitespace (Uchar.to_int (Uchar.utf_decode_uchar d))
      && loop (i + Uchar.utf_decode_length d) in
  loop 0

let blank_field entry =
  [ "summary", entry.summary; "example", entry.example;
    "counterexample", entry.counterexample; "rationale", entry.rationale;
    "reference", entry.reference; "probe", entry.probe ]
  |> List.find_opt (fun (_, text) -> blank text)

let rec add_entries pack rows = function
  | [] -> Ok rows
  | (entry : entry) :: rest ->
      if not (valid_id entry.id) then Error ("invalid entry id: " ^ entry.id)
      else if By_id.mem entry.id rows then Error ("duplicate entry id: " ^ entry.id)
      else match blank_field entry with
        | Some (field, _) -> Error (entry.id ^ ": blank " ^ field)
        | None ->
            let row = { pack_id = pack.id; version = pack.version; entry } in
            add_entries pack (By_id.add entry.id row rows) rest

let build packs =
  let rec collect catalog = function
    | [] -> Ok catalog
    | pack :: rest ->
        if not (valid_id pack.id) then Error ("invalid pack id: " ^ pack.id)
        else if By_id.mem pack.id catalog.versions then Error ("duplicate pack id: " ^ pack.id)
        else if pack.version <= 0 then Error (pack.id ^ ": nonpositive version")
        else if pack.entries = [] then Error (pack.id ^ ": empty entries")
        else
          let* rows = add_entries pack catalog.rows pack.entries in
          let versions = By_id.add pack.id pack.version catalog.versions in
          collect { versions; rows } rest in
  collect { versions = By_id.empty; rows = By_id.empty } packs

let find catalog id = By_id.find_opt id catalog.rows
let inventory catalog = By_id.bindings catalog.versions

type scope = All | Facets of string list

module Facet = Set.Make (String)

let select catalog ~scope ~kind =
  let requested = match scope with
    | All -> Facet.empty
    | Facets ids -> Facet.of_list ids in
  (* Membership uses the original request: a hit closes a gap, not the facet. *)
  let collect _ row (hits, gaps) =
    if (scope = All || Facet.mem row.pack_id requested)
       && (match kind with None -> true | Some k -> row.entry.kind = k)
    then row :: hits, Facet.remove row.pack_id gaps
    else hits, gaps in
  let hits, gaps = By_id.fold collect catalog.rows ([], requested) in
  List.rev hits, Facet.elements gaps
