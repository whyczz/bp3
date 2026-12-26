open OUnit2
open Bp3.Taste.Descriptor

let definition = {
  name = "cap.topics"; version = 1; purpose = "suggest topics";
  event = "committed"; projection = "messages"; review = "correct_topics";
  input = Shape Text; context = Shape (Optional Text); proposal = Shape (List Text);
  answer = Shape (Optional (List Text));
  vocabulary = { version = 2; labels = ["lifts"; "unknown"] }; exclusions = []
}

let ok = function
  | Ok x -> x
  | Error (Invalid_descriptor es) -> assert_failure (String.concat "; " es)

let rejected = function
  | Error (Invalid_descriptor (_ :: _)) -> ()
  | _ -> assert_failure "expected Invalid_descriptor"

let roundtrip d =
  let raw = ok (encode d) in
  let restored = ok (decode raw) in
  assert_equal d restored;
  assert_equal raw (ok (encode restored))

let rec generated = function
  | 0 -> [Shape Text]
  | n -> generated (n - 1) |> List.concat_map (fun (Shape s) ->
      [Shape (List s); Shape (Optional s);
       Shape (Record ("pair", Field ("x", s, Field ("y", Text, End))))])

let same (Shape a) (Shape b) =
  let vocabulary = definition.vocabulary in
  Option.is_some (equal { shape = a; vocabulary } { shape = b; vocabulary })

let shapes _ =
  let cases = generated 3 @ [
    Shape (Record ("pair", Field ("y", Text, Field ("x", Text, End))));
    Shape (Record ("pair", Field ("x", Text, Field ("y", Text, End))));
    Shape (Record ("other", Field ("x", Text, Field ("y", Text, End))));
    Shape (List Text); Shape (List (Record ("text", End)));
  ] in
  List.iter (fun input ->
    roundtrip { definition with input };
    List.iter (fun y -> assert_equal (input = y) (same input y)) cases) cases;
  let vocabulary = definition.vocabulary in
  let a = { shape = Text; vocabulary } in
  List.iter (fun vocabulary -> assert_equal None (equal a { a with vocabulary }))
    [{ vocabulary with version = 3 }; { vocabulary with labels = [] }]

let raw = ok (encode definition)
let replace before after =
  let rec find i =
    if String.starts_with ~prefix:before (String.sub raw i (String.length raw - i))
    then i else find (i + 1)
  in
  let i = find 0 in
  let j = i + String.length before in
  String.sub raw 0 i ^ after ^ String.sub raw j (String.length raw - j)

let bytes _ =
  let fill = 65536 - String.length raw in
  let exact = { definition with purpose = definition.purpose ^ String.make fill 'x' } in
  assert_equal 65536 (String.length (ok (encode exact)));
  roundtrip exact;
  rejected (decode (ok (encode exact) ^ " "));
  rejected (encode { exact with purpose = exact.purpose ^ "x" })

let literal_del _ =
  (* DEL may be literal JSON. Preserve adjacent escaped backslashes too. *)
  let prefix = {|\\u007f\\|} ^ "\x7f" in
  let filler = String.make (65536 - String.length raw - String.length prefix) 'z' in
  let wire = replace definition.purpose (prefix ^ filler ^ definition.purpose) in
  assert_equal 65536 (String.length wire);
  let restored = ok (decode wire) in
  assert_equal ("\\u007f\\\x7f" ^ filler ^ definition.purpose) restored.purpose;
  assert_equal wire (ok (encode restored));
  roundtrip restored

let depth _ =
  let rec nested = function
    | 0 -> Shape Text
    | n -> let Shape x = nested (n - 1) in Shape (List x)
  in
  roundtrip { definition with input = nested 30 };
  rejected (encode { definition with input = nested 31 });
  let too_deep = String.make 33 '[' ^ "not even JSON" in
  assert_equal (Error (Invalid_descriptor ["depth exceeds 32"])) (decode too_deep);
  roundtrip { definition with purpose = "\\\"{[" ^ String.make 100 '[' ^ "\\" }

let widths _ =
  let names n = List.init n string_of_int in
  roundtrip { definition with exclusions = names 256 };
  rejected (encode { definition with exclusions = names 257 });
  let array n = "[" ^ String.concat "," (List.map (Printf.sprintf "%S") (names n)) ^ "]" in
  rejected (decode (replace "[]" (array 257)));
  let record keys =
    let member k = Printf.sprintf {|"%s":{"tag":"text"}|} k in
    replace {|{"tag":"text"}|}
      ({|{"tag":"record","name":"test","fields":{|} ^
       String.concat "," (List.map member keys) ^ "}}")
  in
  roundtrip (ok (decode (record (names 64))));
  List.iter (fun keys -> rejected (decode (record keys))) [names 65; ["x"; "x"]; [""]]

let invalid _ =
  List.iter (fun s -> rejected (decode s)) [
    ""; raw ^ raw; replace "cap.topics" "\255"; replace "cap.topics" {|\ud800|};
    replace "cap.topics" {|\udfff|}; replace "cap.topics" "line\nbreak";
    replace {|"format":1|} "format:1"; replace "{" "{/*comment*/";
    replace "{" {|{"version":3,|}; replace "{" {|{"run":"no",|};
    replace {|"format":1|} {|"format":2|}; replace "text" "script";
    replace {|"tag":"text"|} {|"tag":"text","item":{}|};
    replace "lifts" "unknown"; replace "cap.topics" " ";
    replace "{" {|{"format":1,|}; replace "[]" "[1,]";
  ];
  match encode { definition with name = ""; version = 0; event = " " } with
  | Error (Invalid_descriptor errors) ->
      assert_equal ["name must be nonblank UTF-8"; "version must be positive";
                    "event must be nonblank UTF-8"] errors
  | Ok _ -> assert_failure "lost independent errors"

let () = run_test_tt_main ("descriptor" >::: [
  "shapes" >:: shapes; "bytes" >:: bytes; "depth" >:: depth;
  "literal_del" >:: literal_del; "widths" >:: widths; "invalid" >:: invalid
])
