(* Exact-byte SHA-256 (FIPS 180-4, sections 4–6). No text normalization. *)
let sha256 bytes =
  let open Int32 in
  let rotate x n = logor (shift_right_logical x n) (shift_left x (32 - n)) in
  let xor3 x y z = logxor x (logxor y z) in
  let big0 x = xor3 (rotate x 2) (rotate x 13) (rotate x 22) in
  let big1 x = xor3 (rotate x 6) (rotate x 11) (rotate x 25) in
  let small0 x = xor3 (rotate x 7) (rotate x 18) (shift_right_logical x 3) in
  let small1 x = xor3 (rotate x 17) (rotate x 19) (shift_right_logical x 10) in
  let choose x y z = logxor (logand x y) (logand (lognot x) z) in
  let majority x y z = xor3 (logand x y) (logand x z) (logand y z) in
  let ( +! ) = add in
  let k = [|
    0x428a2f98l; 0x71374491l; 0xb5c0fbcfl; 0xe9b5dba5l;
    0x3956c25bl; 0x59f111f1l; 0x923f82a4l; 0xab1c5ed5l;
    0xd807aa98l; 0x12835b01l; 0x243185bel; 0x550c7dc3l;
    0x72be5d74l; 0x80deb1fel; 0x9bdc06a7l; 0xc19bf174l;
    0xe49b69c1l; 0xefbe4786l; 0x0fc19dc6l; 0x240ca1ccl;
    0x2de92c6fl; 0x4a7484aal; 0x5cb0a9dcl; 0x76f988dal;
    0x983e5152l; 0xa831c66dl; 0xb00327c8l; 0xbf597fc7l;
    0xc6e00bf3l; 0xd5a79147l; 0x06ca6351l; 0x14292967l;
    0x27b70a85l; 0x2e1b2138l; 0x4d2c6dfcl; 0x53380d13l;
    0x650a7354l; 0x766a0abbl; 0x81c2c92el; 0x92722c85l;
    0xa2bfe8a1l; 0xa81a664bl; 0xc24b8b70l; 0xc76c51a3l;
    0xd192e819l; 0xd6990624l; 0xf40e3585l; 0x106aa070l;
    0x19a4c116l; 0x1e376c08l; 0x2748774cl; 0x34b0bcb5l;
    0x391c0cb3l; 0x4ed8aa4al; 0x5b9cca4fl; 0x682e6ff3l;
    0x748f82eel; 0x78a5636fl; 0x84c87814l; 0x8cc70208l;
    0x90befffal; 0xa4506cebl; 0xbef9a3f7l; 0xc67178f2l |] in
  let state = [| 0x6a09e667l; 0xbb67ae85l; 0x3c6ef372l; 0xa54ff53al;
                 0x510e527fl; 0x9b05688cl; 0x1f83d9abl; 0x5be0cd19l |] in
  let len = String.length bytes in
  let size = (len + 9 + 63) / 64 * 64 in
  let padded = Bytes.make size '\000' in
  Bytes.blit_string bytes 0 padded 0 len;
  Bytes.set padded len '\x80';
  Bytes.set_int64_be padded (size - 8) (Int64.shift_left (Int64.of_int len) 3);
  let w = Array.make 64 0l in
  let rec round i a b c d e f g h =
    if i = 64 then
      Array.iteri (fun j x -> state.(j) <- state.(j) +! x) [|a;b;c;d;e;f;g;h|]
    else
      let t1 = h +! big1 e +! choose e f g +! k.(i) +! w.(i) in
      let t2 = big0 a +! majority a b c in
      round (i + 1) (t1 +! t2) a b c (d +! t1) e f g in
  for block = 0 to size / 64 - 1 do
    for i = 0 to 15 do w.(i) <- Bytes.get_int32_be padded (block * 64 + i * 4) done;
    for i = 16 to 63 do
      w.(i) <- small1 w.(i-2) +! w.(i-7) +! small0 w.(i-15) +! w.(i-16)
    done;
    round 0 state.(0) state.(1) state.(2) state.(3) state.(4) state.(5) state.(6) state.(7)
  done;
  Array.to_list state |> List.map (Printf.sprintf "%08lx") |> String.concat ""
