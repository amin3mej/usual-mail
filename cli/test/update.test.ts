// Bringing the server up to date: a new image under the same name, or a server's file built again, takes the older
// one's place, and a server of another version than the command is pointed out.

import assert from "node:assert/strict";
import { mkdirSync, utimesSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, beforeEach, describe, test } from "node:test";
import { closeAll, FakeDocker, FakeNode, serverFor } from "./fakes.ts";
import { freePort, run, scratch } from "./helpers.ts";

let home: { dir: string; remove: () => void };
let port: number;
let dataDir: string;

beforeEach(async () => {
  home = scratch();
  port = await freePort();
  dataDir = join(home.dir, "data");
});
afterEach(async () => {
  await closeAll();
  home.remove();
});

/** A file changed so many seconds from now, as a build finished then. */
function built(file: string, seconds: number): void {
  const at = Date.now() / 1000 + seconds;
  utimesSync(file, at, at);
}

describe("with Docker", () => {
  const flags = () => ["init", "--mode", "docker", "--data-dir", dataDir, "--port", String(port)];

  async function running(): Promise<{ docker: FakeDocker; opts: { home: string; runner: FakeDocker } }> {
    const docker = new FakeDocker();
    docker.images.add("usual-mail");
    const opts = { home: home.dir, runner: docker };
    assert.equal((await run(flags(), opts)).code, 0);
    docker.calls.length = 0;
    return { docker, opts };
  }

  test("init makes the container again from an image built since, with its time to stop, and pairs no second time", async () => {
    const { docker, opts } = await running();
    docker.build = 2;
    const ran = await run(["init"], opts);
    assert.equal(ran.code, 0, ran.stderr);
    assert.match(ran.stdout, /Usual Mail runs at/);
    assert.deepEqual(docker.verbs().filter((verb) => ["stop", "rm", "run"].includes(verb)), ["stop", "rm", "run"]);
    assert.equal(docker.containers.get("usual-mail")!.madeFrom, "sha256:build-2");
    assert.equal(serverFor(dataDir).calls("pair").length, 1);

    docker.calls.length = 0;
    assert.match((await run(["init"], opts)).stdout, /Nothing changed\./);
    assert.ok(!docker.verbs().includes("run"));
  });

  test("start does the same, whether the server runs or was stopped first", async () => {
    const { docker, opts } = await running();
    assert.equal((await run(["start"], opts)).stdout, `It runs already, at http://127.0.0.1:${port}.\n`);
    docker.build = 2;
    const ran = await run(["start"], opts);
    assert.match(ran.stderr, /What runs is an older build than the one here now, so the server is started again with it\./);
    assert.match(ran.stdout, /^Started\./);
    assert.equal(docker.containers.get("usual-mail")!.madeFrom, "sha256:build-2");

    assert.equal((await run(["stop"], opts)).stdout, "Stopped.\n");
    docker.build = 3;
    assert.equal((await run(["start"], opts)).code, 0);
    assert.equal(docker.containers.get("usual-mail")!.madeFrom, "sha256:build-3");
  });
});

describe("with Node", () => {
  function serverFile(): string {
    const dir = join(home.dir, "usual-mail/server/dist");
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "server.mjs"), "// the server\n");
    built(join(dir, "server.mjs"), -60);
    return join(dir, "server.mjs");
  }

  for (const command of ["init", "start"]) {
    test(`${command} starts the server again when its file was built after it started`, async () => {
      const file = serverFile();
      const node = new FakeNode();
      const opts = { home: home.dir, runner: node };
      const first = await run(["init", "--mode", "node", "--data-dir", dataDir, "--port", String(port), "--server-file", file], opts);
      assert.equal(first.code, 0, first.stderr);
      assert.equal((await run([command], opts)).code, 0);
      assert.equal(node.started.length, 1, "the same build stays");

      built(file, 60);
      const ran = await run([command], opts);
      assert.equal(ran.code, 0, ran.stderr);
      assert.deepEqual(node.signals.map(([, signal]) => signal), ["SIGTERM"]);
      assert.equal(node.started.length, 2);
      assert.equal(serverFor(dataDir).calls("pair").length, 1);
    });
  }
});

describe("a server of another version than the command", () => {
  async function saidAbout(version: string): Promise<string> {
    const docker = new FakeDocker();
    docker.images.add("usual-mail");
    serverFor(dataDir).version = version;
    const ran = await run(["init", "--mode", "docker", "--data-dir", dataDir, "--port", String(port)], { home: home.dir, runner: docker });
    assert.equal(ran.code, 0, ran.stderr);
    return ran.stderr;
  }

  test("older: init says so and how to bring it up to date", async () => {
    assert.match(
      await saidAbout("0.0.9"),
      /The server is version 0\.0\.9, and this command is [\d.]+\. To bring the server up to date, build the image again \(`docker build -t usual-mail <a checkout of Usual Mail>`.*run `usual-mail init` once more\./,
    );
  });

  test("newer: it is the command that needs building", async () => {
    assert.match(await saidAbout("99.10.0"), /The server is version 99\.10\.0, .* Build the command of the server's version too\./);
  });

  test("the same: nothing is said", async () => {
    assert.doesNotMatch(await saidAbout(serverFor(dataDir).version), /is version/);
  });
});
