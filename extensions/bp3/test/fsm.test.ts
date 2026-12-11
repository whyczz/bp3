import { describe, it } from "node:test";
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as path from "node:path";

const pkgPath = path.resolve(import.meta.dirname, "..", "package.json");

describe("extensions/bp3 package manifest", () => {
  it("declares pi.extensions entrypoint and zero runtime npm dependencies", () => {
    const pkg = JSON.parse(fs.readFileSync(pkgPath, "utf8"));
    assert.deepEqual(pkg.pi?.extensions, ["./index.ts"]);
    assert.equal(pkg.dependencies, undefined);
    assert.equal(pkg.devDependencies, undefined);
  });
});
