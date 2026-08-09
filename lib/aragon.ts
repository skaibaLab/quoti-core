export interface CallScriptItem {
  to: string;
  calldata: string;
}

/**
 * Encodes an Aragon call script from an array of function calls
 * @param actions Array of actions to encode
 * @returns Encoded call script bytes
 */
export function encodeCallScript(actions: CallScriptItem[]): string {
  const EXECUTOR_PARAM_MAGIC = "0x00000001";

  const body = actions.reduce<string>((script, action) => {
    const address = action.to.replace(/^0x/, "").padStart(40, "0");
    const data = action.calldata.replace(/^0x/, "");
    const dataLengthBytes = (data.length / 2) | 0;
    const lengthHex = dataLengthBytes.toString(16).padStart(8, "0"); // uint32 big-endian

    return script + address + lengthHex + data;
  }, "");

  return EXECUTOR_PARAM_MAGIC + body;
}

/**
 * Decodes an Aragon CallsScript (the inverse of encodeCallScript) into its actions.
 * The script is a PACKED byte string (NOT ABI-encoded): a 4-byte spec id (0x00000001)
 * followed, per action, by [20-byte target][4-byte uint32 calldata length][calldata].
 * @param script 0x-prefixed EVMScript hex
 * @returns array of { to, calldata }
 */
export function decodeCallScript(script: string): CallScriptItem[] {
  const s = script.replace(/^0x/, "");
  if (s.slice(0, 8) !== "00000001") {
    throw new Error(`not an Aragon CallsScript (spec id 0x${s.slice(0, 8)}, expected 0x00000001)`);
  }
  const actions: CallScriptItem[] = [];
  let i = 8; // skip the 4-byte spec id
  while (i < s.length) {
    const to = "0x" + s.slice(i, i + 40);
    i += 40;
    const len = parseInt(s.slice(i, i + 8), 16) * 2; // uint32 byte length → hex chars
    i += 8;
    const calldata = "0x" + s.slice(i, i + len);
    i += len;
    actions.push({ to, calldata });
  }
  return actions;
}
