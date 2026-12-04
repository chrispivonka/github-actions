import { expect, test } from "bun:test";
import { greet } from "./src/greet";

test("greets by name", () => {
  expect(greet("bun")).toBe("Hello, bun!");
});
