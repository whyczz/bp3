(* Pure dependency reference parser and shared cross-repo resolution types.
   Lives in bp3_quest so both bp3_quest (Quest_spec, Chapter) and bp3_map
   (Quest_map, Quest_map_io) share one grammar and one resolution ADT with
   zero library circularity. *)

type t =
  | Local of string
  | Cross_repo of { repo : string; slug : string }

type target_status =
  | Target_landed
  | Target_unlanded of string
  | Target_canceled

type 'a resolution =
  | Resolved of 'a
  | Missing_repo of string
  | Missing_repo_path of { repo : string; root_path : string }
  | Unknown_target
  | Ambiguous_target

let parse s =
  match String.split_on_char ':' s with
  | [ slug ] ->
      if Store.valid_slug slug then Ok (Local slug)
      else Error ("invalid dependency slug: " ^ s)
  | [ repo; slug ] ->
      if Store.valid_slug repo && Store.valid_slug slug then
        Ok (Cross_repo { repo; slug })
      else
        Error ("invalid cross-repo dependency ref (expected <repo>:<slug>): " ^ s)
  | _ ->
      Error ("invalid cross-repo dependency ref (expected <repo>:<slug>): " ^ s)

let is_valid s = Result.is_ok (parse s)

let to_string = function
  | Local slug -> slug
  | Cross_repo { repo; slug } -> repo ^ ":" ^ slug

let is_cross_repo = function
  | Local _ -> false
  | Cross_repo _ -> true
