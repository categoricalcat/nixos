// Idempotent declarative reconciler for Jellyfin v12.4 REST APIs.
//
// Entry module for the jellyfin-reconcile wrapper (node <this file>): loads
// Nix-generated targets JSON and systemd LoadCredential secrets, completes
// the startup wizard on a cold first boot if needed, converges system,
// encoding, branding, libraries, users, and plugins, and triggers an
// in-process restart only when EnableMetrics toggles or a plugin installs.

import { usage } from "../ts-lib/cli.ts";
import { readCredential } from "../ts-lib/credentials.ts";
import { isAuthStatusError } from "../ts-lib/http.ts";
import { fromPromise, Result } from "../ts-lib/outcome.ts";
import { decodeJsonFile } from "../ts-lib/schema.ts";
import {
  JellyfinClient,
  waitAuthenticatedReady,
  waitPublicReady,
  waitRestartComplete,
} from "./client.ts";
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
  Targets,
} from "./resources.ts";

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

  if (Result.isSuccess(initialReadiness)) return;

  if (!isAuthStatusError(initialReadiness.failure)) {
    throw initialReadiness.failure;
  }

  const didAuthenticate = await canAuthenticateAdminFallback(
    client,
    targets,
    credentialsDirectory,
  );

  if (!didAuthenticate) throw initialReadiness.failure;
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
    usage(
      `usage: ${process.argv[1] ?? "jellyfin-reconcile"} <targets.json> <credentials-dir>`,
    );
    return;
  }

  const parsed = decodeJsonFile(
    Targets,
    targetsPath,
    "invalid jellyfin reconcile targets",
  );

  const { changes, restarted } = await reconcile(parsed, credentialsDirectory);
  console.log(
    `jellyfin-reconcile: done (changes=${String(changes)}, restarted=${String(restarted)})`,
  );
};

if (import.meta.main) {
  await main();
}
