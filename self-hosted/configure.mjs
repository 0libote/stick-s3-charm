import { randomBytes } from "node:crypto";
import { lstatSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: {
    name: { type: "string", default: "charm-link-owner-beta" },
    subdomain: { type: "string" },
    "account-id": { type: "string" },
    "d1-id": { type: "string" },
    "kv-id": { type: "string" },
  },
});

const label = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;
const identifier = /^[a-f0-9]{32}$/i;
const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
const { name, subdomain, "account-id": account, "d1-id": database, "kv-id": kv } = values;
if (!label.test(name) || name.length > 51 || !subdomain || !label.test(subdomain) ||
    !account || !identifier.test(account) || !database || !uuid.test(database) || !kv || !identifier.test(kv)) {
  throw new Error("Supply a Worker name, workers.dev subdomain label, account ID, D1 ID and KV ID.");
}

const directory = join(homedir(), ".config", "charm-bridge", name);
mkdirSync(directory, { recursive: true, mode: 0o700 });
const folder = lstatSync(directory);
if (!folder.isDirectory() || folder.uid !== process.getuid() || (folder.mode & 0o077)) {
  throw new Error("The Charm credential directory must be private and owned by the current user.");
}
const secretPath = join(directory, "owner-secrets.json");
try {
  writeFileSync(secretPath, JSON.stringify({ OWNER_KEY: randomBytes(32).toString("hex") }) + "\n", {
    flag: "wx", mode: 0o600,
  });
} catch (error) {
  if (error.code !== "EEXIST") throw error;
  const file = lstatSync(secretPath);
  if (!file.isFile() || file.uid !== process.getuid() || (file.mode & 0o077)) {
    throw new Error("The existing Charm credentials must be a private file owned by the current user.");
  }
}

const config = JSON.parse(readFileSync(new URL("./wrangler.jsonc", import.meta.url), "utf8"));
config.name = name;
config.account_id = account;
config.vars.BRIDGE_ORIGIN = `https://${name}.${subdomain}.workers.dev`;
config.d1_databases[0].database_name = name;
config.d1_databases[0].database_id = database;
config.kv_namespaces[0].id = kv;
writeFileSync(new URL("./wrangler.local.jsonc", import.meta.url), JSON.stringify(config, null, 2) + "\n", {
  mode: 0o600, flag: "wx",
});
console.log("Wrote wrangler.local.jsonc and prepared owner credentials at " + secretPath);
