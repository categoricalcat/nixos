// Idempotent declarative reconciler for Jellyfin v12.4 REST APIs.
//
// Entry module for the jellyfin-reconcile wrapper (node <this file>): loads
// Nix-generated targets JSON and systemd LoadCredential secrets, completes
// the startup wizard on a cold first boot if needed, converges system,
// encoding, branding, libraries, users, and plugins, and triggers an
// in-process restart only when EnableMetrics toggles or a plugin installs.

import { readFileSync } from "node:fs";

import {
  JellyfinClient,
  waitAuthenticatedReady,
  waitPublicReady,
  waitRestartComplete,
} from "./client.ts";
import { isRecord, readCredential } from "./guards.ts";
import { errorMessage, fromPromise } from "./outcome.ts";
import {
  canAuthenticateAdminFallback,
  completeStartupWizard,
  installMissingPlugins,
  reconcileBranding,
  reconcileEncoding,
  reconcileLibraries,
  reconcilePluginConfigs,
  reconcileSystem,
  reconcileUsers,
  type Targets,
} from "./resources.ts";

const isTargets = (value: unknown): value is Targets =>
  isRecord(value) && typeof value["baseUrl"] === "string";

const ensureAuthenticated = async (
  client: JellyfinClient,
  targets: Targets,
  credentialsDirectory: string,
  wasWizardJustCompleted: boolean,
): Promise<void> => {
  const initialReadiness = await fromPromise(
    waitAuthenticatedReady(
      client,
      wasWizardJustCompleted ? 10 : 120,
      wasWizardJustCompleted ? 3 : 20,
    ),
  );

  if (initialReadiness.ok) return;

  if (!/HTTP 40[13]/.test(errorMessage(initialReadiness.error))) {
    throw initialReadiness.error;
  }

  const didAuthenticate = await canAuthenticateAdminFallback(
    client,
    targets,
    credentialsDirectory,
  );

  if (!didAuthenticate) throw initialReadiness.error;
  await waitAuthenticatedReady(client, 30, 5);
};

export const reconcile = async (
  targets: Targets,
  credentialsDirectory: string,
): Promise<{ changes: number; restarted: boolean }> => {
  const apiKey = readCredential(credentialsDirectory, "api_key");
  const client = new JellyfinClient(targets.baseUrl, apiKey);
  const publicInfo = await waitPublicReady(client);
  let wasWizardJustCompleted = false;

  if (publicInfo["StartupWizardCompleted"] !== true) {
    await completeStartupWizard(client, targets, credentialsDirectory);
    wasWizardJustCompleted = true;
  }

  await ensureAuthenticated(
    client,
    targets,
    credentialsDirectory,
    wasWizardJustCompleted,
  );

  let changes = wasWizardJustCompleted ? 1 : 0;
  const systemResult = await reconcileSystem(client, targets.system);
  changes += systemResult.changed;
  changes += await reconcileEncoding(client, targets.encoding);
  changes += await reconcileBranding(client, targets.branding);
  changes += await reconcileLibraries(
    client,
    targets.libraries,
    targets.pruneLibraries === true,
  );
  changes += await reconcileUsers(client, targets.users, credentialsDirectory);
  const installedPlugins = await installMissingPlugins(client, targets.plugins);
  changes += installedPlugins;

  let isRestarted = false;

  if (systemResult.needsRestart || installedPlugins > 0) {
    await client.req("POST", "System/Restart");
    isRestarted = true;
    await waitRestartComplete(client);
    await ensureAuthenticated(client, targets, credentialsDirectory, false);
  }

  changes += await reconcilePluginConfigs(client, targets.plugins);
  return { changes, restarted: isRestarted };
};

export const main = async (): Promise<void> => {
  const [targetsPath, credentialsDirectory] = process.argv.slice(2);

  if (
    targetsPath === undefined ||
    credentialsDirectory === undefined ||
    process.argv.length !== 4
  ) {
    console.error(
      `usage: ${process.argv[1] ?? "jellyfin-reconcile"} <targets.json> <credentials-dir>`,
    );
    process.exitCode = 2;
    return;
  }

  const parsed: unknown = JSON.parse(readFileSync(targetsPath, "utf8"));
  if (!isTargets(parsed)) throw new Error("invalid jellyfin reconcile targets");

  const { changes, restarted } = await reconcile(parsed, credentialsDirectory);
  console.log(
    `jellyfin-reconcile: done (changes=${String(changes)}, restarted=${String(restarted)})`,
  );
};

if (import.meta.main) {
  await main();
}
