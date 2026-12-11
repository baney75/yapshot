import { expect, test } from "vitest";
import manifest from "../src-tauri/tauri.conf.json";

test("the app ID follows the current binary while old Linux shortcuts still launch it", () => {
  const { mainBinaryName, productName, identifier, bundle } = manifest;
  expect(mainBinaryName).toBe(productName.toLowerCase());
  expect(identifier).toBe(`com.baney.${mainBinaryName}`);
  for (const pkg of [bundle.linux.deb, bundle.linux.rpm]) {
    expect(pkg.provides).not.toContain(mainBinaryName);
    for (const alias of ["shotate", "snapmark"] as const) {
      expect(pkg.provides).toContain(alias);
      expect(pkg.files[`/usr/bin/${alias}`]).toBe("linux/old-command");
    }
  }
});
