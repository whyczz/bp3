(* Never split a field just to pack it beside another one. After escaping,
   every displayed byte occupies one column. *)
let layout columns fields =
  let width = max 1 columns in
  let out = Buffer.create 256 in
  let rec wrap text start =
    let remaining = String.length text - start in
    Buffer.add_substring out text start (min width remaining);
    if remaining > width then (Buffer.add_char out '\n'; wrap text (start + width))
    else remaining
  in
  let append used text =
    if width >= 80 && used > 0 && used + 3 + String.length text <= width then (
      Buffer.add_string out " | ";
      Buffer.add_string out text;
      used + 3 + String.length text)
    else (
      if Buffer.length out > 0 then Buffer.add_char out '\n';
      wrap text 0)
  in
  ignore (List.fold_left append 0 fields);
  Buffer.contents out
