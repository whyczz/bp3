type selection_error = No_handoff | Commit_mismatch

(* Ledger order is authoritative even when clocks or commits repeat. *)
let select revisions commit =
  match List.rev revisions with
  | [] -> Error No_handoff
  | latest :: _ when commit = None -> Ok latest
  | newest_first ->
      match List.find_opt (fun r -> Some r.Store.rev_commit = commit) newest_first with
      | Some revision -> Ok revision
      | None -> Error Commit_mismatch
