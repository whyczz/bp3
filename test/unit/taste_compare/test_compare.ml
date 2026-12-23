open Bp3.Taste
open Agent

let ok = Result.get_ok
let stamp : Store.stamp = {item_id="i";evidence=1;revision=0;run_id=None}
let assignment payload = Some {assignment_id="work";taste_version=2;stamp;payload}
let valid _ = true

let round_trip shape x =
  let raw = ok (render ~authorized:true shape ~valid x) in
  assert (decode ~authorized:true shape ~valid raw = Ok x);
  assert (decode ~authorized:false shape ~valid raw = Error Forbidden);
  raw

let () =
  let open Descriptor in
  let work = Record ("work",Field ("title",Text,End)) in
  let raw = round_trip work (assignment ("Dune",())) in
  assert (not (String.contains raw '['));
  let message = Record ("child",Field ("span",Text,Field ("vocabulary",List Text,
    Field ("proposal",Optional (List Text),End)))) in
  List.iter (fun p -> ignore (round_trip message
    (assignment ("0:12",(["bp3";"unknown"],(p,())))))) [None;Some ["bp3"]];
  assert (round_trip Text None = {|{"ok":true,"data":{"item":null}}|});
  assert (render ~authorized:false Text ~valid:(fun _ -> assert false)
    (assignment "private") = Error Forbidden);
  assert (render ~authorized:true Text ~valid (assignment (String.make limit 'x'))
    = Error Invalid_suggestion);
  let req = request ~authorized:true Text ~valid:((=) "film") in
  let bad raw e = assert (req raw = Error e) in
  bad {|{"version":2}|} Protocol_version;
  List.iter (fun raw -> bad raw Invalid_suggestion)
    ["?";"{}";{|{"version":1,"version":2}|};{|{"version":1,}|}];
  assert (failure Protocol_version = (1,"E_PROTOCOL_VERSION"));
  assert (failure Invalid_suggestion = (2,"E_INVALID_SUGGESTION"));
  assert (request ~authorized:false Text ~valid "{}" = Error Forbidden)
