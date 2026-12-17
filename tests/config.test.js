"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const test = require("node:test");
const vm = require("node:vm");
const path = require("node:path");
const read = (file) => fs.readFileSync(path.join(__dirname, "..", "tools", "clash", file), "utf8");
const source = read("01-link.js");
const pac = vm.runInNewContext(read("openai.pac") + "\nFindProxyForURL");
const run = (config, script = source) => JSON.parse(JSON.stringify(
  vm.runInNewContext(script + "\nmain(config)", { config }, { timeout: 1000 })
));
const minimal = { rules: ["MATCH,Sample"] };
const campus = "DOMAIN-SUFFIX,fzu.edu.cn,DIRECT";

test("PAC covers suffixes, case, trailing dots and voice host", () => {
  for (const host of ["chatgpt.com", "WS.ChatGPT.com.", "api.openai.com",
      "files.oaiusercontent.com", "cdn.oaistatic.com", "oaistatsig.com",
      "edge.chatgpt.livekit.cloud"]) {
    assert.equal(pac("https://" + host, host), "PROXY 127.0.0.1:7897; DIRECT");
  }
});

test("PAC rejects lookalike hostnames and leaves campus and localhost alone", () => {
  for (const host of ["notopenai.com", "openai.com.example.org", "openaiXcom",
      "evilchatgpt.com", "www.fzu.edu.cn", "127.0.0.1", "localhost", "livekit.cloud"]) {
    assert.equal(pac("https://" + host, host), "DIRECT");
  }
});

test("idempotent rule ordering; no extra proxies or group selection", () => {
  const config = {
    ...minimal,
    rules: ["PROCESS-NAME,Example,Sample", campus, "MATCH,Sample", campus],
    proxies: [{name: "n", server: "192.0.2.4"}, {name: "n2", server: "192.0.2.4"}],
    "proxy-groups": [{name: "Sample", type: "select", proxies: ["n", "n2"]}],
    dns: {enable: true}, tun: {enable: true}, "unified-delay": true
  };
  const original = JSON.stringify(config);
  const out = run(config);
  assert.equal(JSON.stringify(config), original);
  assert.deepEqual(run(out), out);
  assert.deepEqual(out.rules, [campus, "PROCESS-NAME,Example,Sample", "MATCH,Sample"]);
  assert.equal(out.sniffer["skip-dst-address"].filter(x => x === "192.0.2.4/32").length, 1);
  for (const key of ["proxies", "proxy-groups", "dns", "tun", "unified-delay"]) {
    assert.deepEqual(out[key], config[key]);
  }
});

test("preserves sniffer customizations and existing ports", () => {
  const sniffer = {
    "skip-domain": ["+.example.org"], "skip-src-address": ["192.0.2.0/24"],
    "skip-dst-address": ["198.51.100.0/24"], "override-destination": false,
    sniff: {HTTP: {ports: [80]}, QUIC: {ports: [443]}, TLS: {ports: ["443", 8443]}}
  };
  const out = run({...minimal, sniffer}).sniffer;
  assert.deepEqual(out.sniff.TLS.ports, ["443", 8443]);
  assert.equal(out.sniff.TLS["override-destination"], true);
  assert.equal(out["override-destination"], false);
  assert.equal(out["parse-pure-ip"], true);
  for (const key of ["HTTP", "QUIC"]) assert.deepEqual(out.sniff[key], sniffer.sniff[key]);
  for (const key of ["skip-domain", "skip-dst-address", "skip-src-address"]) {
    assert.ok(out[key].includes(sniffer[key][0]));
  }
});

test("campus-only mode does not enable TLS changes", () => {
  assert.deepEqual(run(minimal, source.replace("repairTLS = true", "repairTLS = false")),
    { rules: [campus, ...minimal.rules] });
});

test("invalid config, legacy formats and conflicting rules stop before changes", () => {
  for (const invalid of [{}, {rules: []}, {...minimal, sniffer: {sniffing: ["tls"]}},
      {...minimal, sniffer: {sniff: {TLS: {ports: 443}}}},
      {rules: ["DOMAIN-SUFFIX, fzu.edu.cn, REJECT", "MATCH,Sample"]}]) {
    assert.throws(() => run(invalid), /01 Link/);
  }
});

test("uses an existing group only when explicitly requested", () => {
  const custom = source.replace('const group = ""', 'const group = "Sample"');
  assert.throws(() => run(minimal, custom), /01 Link/);
  const config = {...minimal, "proxy-groups": [{name: "Sample"}]};
  const out = run(config, custom);
  assert.deepEqual(run(out, custom), out);
  assert.equal(out.rules[0], campus);
  assert.ok(out.rules.includes("DOMAIN-SUFFIX,chatgpt.com,Sample"));
  assert.equal(out.rules.at(-1), "MATCH,Sample");
});

const optIn = source.replace("const failover = []", 'const failover = ["Auto", "Fast", "Spare"]');
const nodes = [{name: "Fast", server: "example.org"}, {name: "Spare", server: "example.org"}];
const auto = {name: "Auto", type: "url-test", proxies: ["Spare", "Fast"],
              url: "https://example.org/check", tolerance: 15, "expected-status": "204"};
const select = {name: "Sample", type: "select", proxies: ["Auto", "Spare", "Fast"]};
const pair = {...minimal, proxies: nodes, "proxy-groups": [select, auto]};

test("fallback is opt-in, ordered, independent of TLS and idempotent", () => {
  const original = JSON.stringify(pair);
  assert.deepEqual(run(pair)["proxy-groups"], [select, auto]);
  const script = optIn.replace("repairTLS = true", "repairTLS = false");
  const out = run(pair, script);
  assert.deepEqual(run(out, script), out);
  assert.deepEqual(out["proxy-groups"], [select, {name:"Auto", type:"fallback",
    proxies:["Fast","Spare"], url:auto.url, "expected-status":"204", lazy:false, interval:6, timeout:4000}]);
  assert.equal(JSON.stringify(pair), original);
  assert.deepEqual(out.proxies, nodes);
});

test("refuses mixed servers, hidden members, duplicate or ambiguous selections", () => {
  for (const patch of [{type:"select"}, {url:""}, {use:["Feed"]}, {"include-all":true},
      {filter:"Spare"}, {proxies:["Fast","Spare","Third"]}, {proxies:["Fast","Fast"]}]) {
    assert.throws(() => run({...pair, "proxy-groups":[{...auto, ...patch}]}, optIn), /01 Link/);
  }
  for (const proxies of [[nodes[0]], [...nodes, nodes[1]], [nodes[0], {...nodes[1], server:"elsewhere"}],
      [nodes[0], {...nodes[1], "dialer-proxy":"Elsewhere"}]]) {
    assert.throws(() => run({...pair, proxies}, optIn), /01 Link/);
  }
  assert.throws(() => run(pair, optIn.replace('"Fast", "Spare"', '"Fast", "Fast"')), /01 Link/);
});
