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

(* Bump the pack version on content changes; never recycle an entry ID. *)
let cli_pack = {
  id = "cli"; version = 1; entries = [
    {
      id = "cli-layout"; kind = Reference;
      summary = "Keep parsing and presentation outside the query API.";
      example = "For nested verbs, compare a parser library that generates help with a small flag table. Pass a typed request to list_pending.";
      counterexample = "Pass raw argv to the query and maintain a second list of flags in the help renderer.";
      rationale = "Generated help limits drift as verbs multiply; a table can avoid a new dependency for one fixed verb.";
      reference = "OCaml Stdlib.Arg.parse_argv and Arg.usage_string";
      probe = "Add a flag alias. Which declarations, usage lines and query tests have to change?";
    };
    {
      id = "cli-limit"; kind = Coding;
      summary = "Validate a requested limit before starting work.";
      example = "For a 1..100 contract, parse --limit once, reject overflow and out-of-range values, then pass the count to the query.";
      counterexample = "Silently clamp --limit 1000 to 100 or treat malformed input as unlimited.";
      rationale = "A typo can truncate an export or trigger unbounded work without the caller noticing.";
      reference = "OCaml Stdlib.int_of_string_opt (conversion, not range validation)";
      probe = "Try 0, 1, 100, 101 and a hundred digits. Which inputs reach the reader?";
    };
    {
      id = "cli-exits"; kind = Testing;
      summary = "Test output channels and exit status together.";
      example = "For a JSON list command, assert [] on stdout and exit 0 for no matches; for an unknown flag assert empty stdout, usage on stderr and exit 2.";
      counterexample = "Search merged output for a usage string while returning exit 0 on invalid input.";
      rationale = "A pipeline needs to distinguish a valid empty list from a failed request without parsing prose.";
      reference = "POSIX Shell Command Language: Pipelines and Exit Status";
      probe = "Capture stdout, stderr and status separately. Can a diagnostic be mistaken for a result?";
    };
    {
      id = "cli-scan"; kind = Profiling;
      summary = "Measure work behind a bounded result, including competing writes.";
      example = "Hold the limit at ten. Compare rows scanned, rows returned and writer wait as rare matches move to the end of a growing table.";
      counterexample = "Infer a ten-row scan and negligible contention from ten results.";
      rationale = "An unindexed filter can still force a full scan. A long read can delay a writer in rollback-journal mode.";
      reference = "SQLite EXPLAIN QUERY PLAN and Isolation In SQLite";
      probe = "Repeat with a competing writer and a fixed journal mode. Does an index change the scan and commit delay?";
    };
  ]
}

let ocaml_pack = {
  id = "ocaml"; version = 1; entries = [
    {
      id = "ocaml-layout"; kind = Reference;
      summary = "Choose module boundaries by semantics, not by record shape.";
      example = "Extract a shared decoder with Json_decode when two readers require the same fields, defaults and errors. Keep file access in their callers.";
      counterexample = "Keep separate decoders when a missing limit means inherit in a patch but is an error in a full record. Share only the integer parser.";
      rationale = "A decoder library can share validation without coupling policy. One default for both readers would hide missing data or reject valid patches.";
      reference = "src/quest/json_decode.ml: field and strict_object";
      probe = "Delete the limit field in both inputs. Should both readers reject it, supply a default or preserve a prior value?";
    };
    {
      id = "ocaml-names"; kind = Coding;
      summary = "Name the operation and expose its inputs.";
      example = "Use list_pending ~limit rows for a query over pending items.";
      counterexample = "Use process_data config and read the row source from a global.";
      rationale = "A named parameter makes the bound visible and removes the query's dependency on unrelated configuration.";
      reference = "OCaml manual: Labeled arguments";
      probe = "Can a caller vary the limit and rows in a test without changing the environment?";
    };
    {
      id = "ocaml-decode"; kind = Testing;
      summary = "Check independent field errors in one decoding pass.";
      example = "Combine the name and count decoders with let+ and and+ in Json_decode. Give both fields wrong types and assert both field paths.";
      counterexample = "Chain independent fields with let* and test only the first error.";
      rationale = "Reporting both errors saves a second edit cycle. Sequential binding fits a later check that needs the earlier value.";
      reference = "src/quest/json_decode.ml: both and ( and+ )";
      probe = "Fix each field in turn. Does only the corresponding diagnostic disappear?";
    };
    {
      id = "ocaml-alloc"; kind = Profiling;
      summary = "Separate allocation rate and peak retention from latency.";
      example = "Compare a list and a streaming fold on identical inputs. Sample live words after major collections for peak live data, and time separate uninstrumented runs.";
      counterexample = "Pick the list by latency alone on a tiny input and infer memory use from total allocations.";
      rationale = "A short-lived allocation can be reclaimed quickly; retained rows grow with input size. Sparse samples can miss a transient peak.";
      reference = "OCaml Stdlib.Gc.stat, Gc.allocated_bytes and Gc.full_major";
      probe = "Double the batch size at fixed output size. Which implementation keeps prior rows reachable?";
    };
  ]
}

let builtins = [ cli_pack; ocaml_pack ]
