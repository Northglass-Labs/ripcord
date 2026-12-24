import { MAX_NAME_CODE_POINTS } from "./limits";

// 1 to 64 code points, not blank after trimming, no C0 or C1 control characters.
export function isValidName(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const length = [...value].length;
  if (length < 1 || length > MAX_NAME_CODE_POINTS) return false;
  if (value.trim().length === 0) return false;
  for (const char of value) {
    const code = char.codePointAt(0) as number;
    if (code <= 0x1f || (code >= 0x7f && code <= 0x9f)) return false;
  }
  return true;
}
