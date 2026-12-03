(* backpack — pure OCaml parser, validator, and serializer for committed
   per-repo backpack.json manifests (lifecycle-and-concepts manifest.1 + core.1).
   Uses Yojson.Safe (already in CONSTRAINTS.md; zero custom TOML parser). *)

type lifecycle = Alpha | Beta | Prod

let valid_lifecycles = [ "alpha"; "beta"; "prod" ]

let lifecycle_of_string = function
  | "alpha" -> Some Alpha
  | "beta" -> Some Beta
  | "prod" -> Some Prod
  | _ -> None

let lifecycle_to_string = function
  | Alpha -> "alpha"
  | Beta -> "beta"
  | Prod -> "prod"

let lifecycle_posture = function
  | Alpha -> "cheapest code: free renames and hard rewrites, no backwards compat required, blast_radius skipped"
  | Beta -> "dogfooding: rewrites allowed, no strict backwards compat (trailing version may matter), blast_radius required"
  | Prod -> "live users/capital: strict backwards compat, migrations, and rollback required; blast_radius emphasized"

type grade_role = Correctness | Craft | Red_chair

let valid_grade_roles = [ "correctness"; "craft"; "red-chair" ]

let grade_role_of_string = function
  | "correctness" -> Some Correctness
  | "craft" -> Some Craft
  | "red-chair" -> Some Red_chair
  | _ -> None

let grade_role_to_string = function
  | Correctness -> "correctness"
  | Craft -> "craft"
  | Red_chair -> "red-chair"

type model_tier = Flash_lite | Flash | Pro

let valid_model_tiers = [ "flash_lite"; "flash"; "pro" ]

let model_tier_of_string = function
  | "flash_lite" -> Some Flash_lite
  | "flash" -> Some Flash
  | "pro" -> Some Pro
  | _ -> None

let model_tier_to_string = function
  | Flash_lite -> "flash_lite"
  | Flash -> "flash"
  | Pro -> "pro"

type role_map = (grade_role * model_tier) list

type grade_roles = {
  gr_micro : role_map;
  gr_standard : role_map;
  gr_high_blast_radius : role_map;
  gr_mechanical_delta : role_map;
}

let default_grade_roles = {
  gr_micro = [ (Correctness, Flash) ];
  gr_standard = [ (Correctness, Flash); (Craft, Flash) ];
  gr_high_blast_radius = [ (Correctness, Flash); (Craft, Pro); (Red_chair, Pro) ];
  gr_mechanical_delta = [ (Correctness, Flash_lite) ];
}

type t = {
  version : int;
  repo : string;
  lifecycle : lifecycle;
  lifecycle_note : string option;
  grade_gate : string option;
  grade_roles : grade_roles;
  warden_grade_wall_s : int option;
  release_target : string option;
}

let has_whitespace s =
  let n = String.length s in
  let rec go i =
    if i >= n then false
    else match s.[i] with
      | ' ' | '\t' | '\n' | '\r' -> true
      | _ -> go (i + 1) in
  go 0

let check_no_dup_keys ~scope fields =
  let seen = Hashtbl.create (List.length fields) in
  let rec go = function
    | [] -> Ok ()
    | (k, _) :: rest ->
        let full = if scope = "" then k else scope ^ "." ^ k in
        if Hashtbl.mem seen k then Error ("duplicate key " ^ full)
        else (Hashtbl.add seen k (); go rest) in
  go fields

let parse_role_map ~lane = function
  | `Assoc fs ->
      let scope = "grade.roles." ^ lane in
      (match check_no_dup_keys ~scope fs with
       | Error e -> Error e
       | Ok () ->
           if fs = [] then Error (scope ^ " must be a non-empty object")
           else
             let rec go acc = function
               | [] -> Ok (List.rev acc)
               | (rk, `String tv) :: rest ->
                   (match grade_role_of_string rk, model_tier_of_string tv with
                    | None, _ ->
                        Error (Printf.sprintf "unknown key %s.%s (expected %s)"
                                 scope rk (String.concat "|" valid_grade_roles))
                    | _, None ->
                        Error (Printf.sprintf "invalid model tier %S at %s.%s (expected %s)"
                                 tv scope rk (String.concat "|" valid_model_tiers))
                    | Some r, Some t -> go ((r, t) :: acc) rest)
               | (rk, _) :: _ ->
                   Error (Printf.sprintf "%s.%s must be a string (%s)"
                            scope rk (String.concat "|" valid_model_tiers)) in
             go [] fs)
  | _ -> Error ("grade.roles." ^ lane ^ " must be an object")

let parse_grade_roles_obj = function
  | `Null -> Ok default_grade_roles
  | `Assoc fs ->
      (match check_no_dup_keys ~scope:"grade.roles" fs with
       | Error e -> Error e
       | Ok () ->
           let micro = ref default_grade_roles.gr_micro in
           let standard = ref default_grade_roles.gr_standard in
           let high = ref default_grade_roles.gr_high_blast_radius in
           let delta = ref default_grade_roles.gr_mechanical_delta in
           let rec go = function
             | [] ->
                 Ok {
                   gr_micro = !micro;
                   gr_standard = !standard;
                   gr_high_blast_radius = !high;
                   gr_mechanical_delta = !delta;
                 }
             | ("micro", v) :: rest ->
                 (match parse_role_map ~lane:"micro" v with
                  | Error e -> Error e
                  | Ok m -> micro := m; go rest)
             | ("standard", v) :: rest ->
                 (match parse_role_map ~lane:"standard" v with
                  | Error e -> Error e
                  | Ok m -> standard := m; go rest)
             | ("high-blast-radius", v) :: rest ->
                 (match parse_role_map ~lane:"high-blast-radius" v with
                  | Error e -> Error e
                  | Ok m -> high := m; go rest)
             | ("mechanical_delta", v) :: rest ->
                 (match parse_role_map ~lane:"mechanical_delta" v with
                  | Error e -> Error e
                  | Ok m -> delta := m; go rest)
             | (k, _) :: _ ->
                 Error ("unknown key grade.roles." ^ k ^ " (expected micro|standard|high-blast-radius|mechanical_delta)") in
           go fs)
  | _ -> Error "grade.roles must be an object"

let parse_grade_obj = function
  | `Null -> Ok (None, default_grade_roles)
  | `Assoc fs ->
      (match check_no_dup_keys ~scope:"grade" fs with
       | Error e -> Error e
       | Ok () ->
           let gate = ref None in
           let roles = ref default_grade_roles in
           let rec go = function
             | [] -> Ok (!gate, !roles)
             | ("gate", `Null) :: rest -> go rest
             | ("gate", `String s) :: rest ->
                 if String.trim s = "" then Error "grade.gate must be non-empty"
                 else (gate := Some s; go rest)
             | ("gate", _) :: _ -> Error "grade.gate must be a string"
             | ("roles", v) :: rest ->
                 (match parse_grade_roles_obj v with
                  | Error e -> Error e
                  | Ok r -> roles := r; go rest)
             | (k, _) :: _ -> Error ("unknown key grade." ^ k) in
           go fs)
  | _ -> Error "grade must be an object"

let parse_warden_obj = function
  | `Null -> Ok None
  | `Assoc fs ->
      (match check_no_dup_keys ~scope:"warden" fs with
       | Error e -> Error e
       | Ok () ->
           let wall = ref None in
           let rec go = function
             | [] -> Ok !wall
             | ("grade_wall_s", `Null) :: rest -> go rest
             | ("grade_wall_s", `Int n) :: rest ->
                 if n <= 0 then Error "warden.grade_wall_s must be > 0"
                 else (wall := Some n; go rest)
             | ("grade_wall_s", _) :: _ -> Error "warden.grade_wall_s must be an integer"
             | (k, _) :: _ -> Error ("unknown key warden." ^ k) in
           go fs)
  | _ -> Error "warden must be an object"

let parse_release_obj = function
  | `Null -> Ok None
  | `Assoc fs ->
      (match check_no_dup_keys ~scope:"release" fs with
       | Error e -> Error e
       | Ok () ->
           let target = ref None in
           let rec go = function
             | [] -> Ok !target
             | ("target", `Null) :: rest -> go rest
             | ("target", `String s) :: rest ->
                 if String.trim s = "" || has_whitespace s then
                   Error "release.target must be a non-empty branch name"
                 else (target := Some s; go rest)
             | ("target", _) :: _ -> Error "release.target must be a string"
             | (k, _) :: _ -> Error ("unknown key release." ^ k) in
           go fs)
  | _ -> Error "release must be an object"

let parse_json = function
  | `Assoc fs ->
      (match check_no_dup_keys ~scope:"" fs with
       | Error e -> Error e
       | Ok () ->
           let version = ref None in
           let repo = ref None in
           let lifecycle = ref None in
           let lifecycle_note = ref None in
           let grade_gate = ref None in
           let grade_roles = ref default_grade_roles in
           let warden_grade_wall_s = ref None in
           let release_target = ref None in
           let rec go = function
             | [] ->
                 (match !version, !repo, !lifecycle with
                  | None, _, _ -> Error "missing required key: version"
                  | _, None, _ -> Error "missing required key: repo"
                  | _, _, None -> Error "missing required key: lifecycle"
                  | Some v, Some r, Some lc ->
                      Ok {
                        version = v;
                        repo = r;
                        lifecycle = lc;
                        lifecycle_note = !lifecycle_note;
                        grade_gate = !grade_gate;
                        grade_roles = !grade_roles;
                        warden_grade_wall_s = !warden_grade_wall_s;
                        release_target = !release_target;
                      })
             | ("version", `Int 1) :: rest -> version := Some 1; go rest
             | ("version", `Int v) :: _ ->
                 Error (Printf.sprintf "unsupported version %d (expected 1)" v)
             | ("version", _) :: _ -> Error "version must be integer 1"
             | ("repo", `String s) :: rest ->
                 if String.trim s = "" || has_whitespace s then
                   Error "repo must be a non-empty slug without spaces"
                 else (repo := Some s; go rest)
             | ("repo", _) :: _ -> Error "repo must be a string"
             | ("lifecycle", `String s) :: rest ->
                 (match lifecycle_of_string s with
                  | Some lc -> lifecycle := Some lc; go rest
                  | None ->
                      Error (Printf.sprintf "invalid lifecycle %S (expected alpha|beta|prod)" s))
             | ("lifecycle", _) :: _ -> Error "lifecycle must be a string (alpha|beta|prod)"
             | ("lifecycle_note", `Null) :: rest -> go rest
             | ("lifecycle_note", `String s) :: rest ->
                 if String.trim s = "" then Error "lifecycle_note must be non-empty"
                 else (lifecycle_note := Some s; go rest)
             | ("lifecycle_note", _) :: _ -> Error "lifecycle_note must be a string"
             | ("grade", v) :: rest ->
                 (match parse_grade_obj v with
                  | Error e -> Error e
                  | Ok (g, r) -> grade_gate := g; grade_roles := r; go rest)
             | ("warden", v) :: rest ->
                 (match parse_warden_obj v with
                  | Error e -> Error e
                  | Ok w -> warden_grade_wall_s := w; go rest)
             | ("release", v) :: rest ->
                 (match parse_release_obj v with
                  | Error e -> Error e
                  | Ok r -> release_target := r; go rest)
             | (k, _) :: _ -> Error ("unknown key " ^ k) in
           go fs)
  | _ -> Error "backpack.json root must be a JSON object"

let parse text =
  try parse_json (Yojson.Safe.from_string text)
  with Yojson.Json_error msg -> Error ("malformed JSON: " ^ msg)

let json_str s = Yojson.Safe.to_string (`String s)

let role_map_to_json (rm : role_map) =
  `Assoc (List.map (fun (r, t) -> (grade_role_to_string r, `String (model_tier_to_string t))) rm)

let grade_roles_to_json (gr : grade_roles) =
  `Assoc [
    ("micro", role_map_to_json gr.gr_micro);
    ("standard", role_map_to_json gr.gr_standard);
    ("high-blast-radius", role_map_to_json gr.gr_high_blast_radius);
    ("mechanical_delta", role_map_to_json gr.gr_mechanical_delta);
  ]

let render t =
  let lines = ref [
    Printf.sprintf "  \"version\": %d" t.version;
    Printf.sprintf "  \"repo\": %s" (json_str t.repo);
    Printf.sprintf "  \"lifecycle\": %s" (json_str (lifecycle_to_string t.lifecycle));
  ] in
  (match t.lifecycle_note with
   | Some note -> lines := !lines @ [ Printf.sprintf "  \"lifecycle_note\": %s" (json_str note) ]
   | None -> ());
  let custom_roles = t.grade_roles <> default_grade_roles in
  (match t.grade_gate, custom_roles with
   | Some g, false ->
       lines := !lines @ [ Printf.sprintf "  \"grade\": { \"gate\": %s }" (json_str g) ]
   | Some g, true ->
       lines := !lines @ [ Printf.sprintf "  \"grade\": { \"gate\": %s, \"roles\": %s }"
                             (json_str g) (Yojson.Safe.to_string (grade_roles_to_json t.grade_roles)) ]
   | None, true ->
       lines := !lines @ [ Printf.sprintf "  \"grade\": { \"roles\": %s }"
                             (Yojson.Safe.to_string (grade_roles_to_json t.grade_roles)) ]
   | None, false -> ());
  (match t.warden_grade_wall_s with
   | Some n -> lines := !lines @ [ Printf.sprintf "  \"warden\": { \"grade_wall_s\": %d }" n ]
   | None -> ());
  (match t.release_target with
   | Some tgt -> lines := !lines @ [ Printf.sprintf "  \"release\": { \"target\": %s }" (json_str tgt) ]
   | None -> ());
  "{\n" ^ String.concat ",\n" !lines ^ "\n}\n"

let default_config ~repo ~target ~lifecycle ?lifecycle_note () =
  {
    version = 1;
    repo;
    lifecycle;
    lifecycle_note;
    grade_gate = Some "make check-full";
    grade_roles = default_grade_roles;
    warden_grade_wall_s = Some 300;
    release_target = Some target;
  }

let render_default ~repo ~target ~lifecycle ?lifecycle_note () =
  render (default_config ~repo ~target ~lifecycle ?lifecycle_note ())

let opt_str = function Some s -> `String s | None -> `Null
let opt_int = function Some n -> `Int n | None -> `Null

let to_json t =
  `Assoc [
    ("version", `Int t.version);
    ("repo", `String t.repo);
    ("lifecycle", `String (lifecycle_to_string t.lifecycle));
    ("lifecycle_note", opt_str t.lifecycle_note);
    ("grade", `Assoc [ ("gate", opt_str t.grade_gate); ("roles", grade_roles_to_json t.grade_roles) ]);
    ("warden", `Assoc [ ("grade_wall_s", opt_int t.warden_grade_wall_s) ]);
    ("release", `Assoc [ ("target", opt_str t.release_target) ]);
  ]

let warning_no_repo_config () =
  `Assoc [
    ("code", `String Names.w_no_repo_config);
    ("message", `String (Layout.manifest_file ^ " not found; run bp3 init-repo --lifecycle <alpha|beta|prod> to create " ^ Layout.manifest_file));
  ]

let load_opt repo_root =
  let path = Filename.concat repo_root Layout.manifest_file in
  if not (Sys.file_exists path) then Ok None
  else
    try
      let ic = open_in_bin path in
      let text = Fun.protect ~finally:(fun () -> close_in ic)
        (fun () -> really_input_string ic (in_channel_length ic)) in
      match parse text with
      | Ok cfg -> Ok (Some cfg)
      | Error e -> Error e
    with Sys_error msg -> Error msg
