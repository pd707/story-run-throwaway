import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const policiesDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../policies');

const JOB = 'orders-job-single-node';
const PERSONAL = 'orders-personal-compute';
const EXPECTED_FILES = [`${JOB}.json`, `${PERSONAL}.json`];

const fixed = (value) => ({ type: 'fixed', value });

const EXPECTED_DEFINITIONS = {
  [JOB]: {
    cluster_type: fixed('job'),
    spark_version: fixed('17.3.x-scala2.13'),
    node_type_id: fixed('n2-standard-4'),
    driver_node_type_id: fixed('n2-standard-4'),
    num_workers: fixed(0),
    'gcp_attributes.availability': fixed('ON_DEMAND_GCP'),
    data_security_mode: fixed('SINGLE_USER'),
    'custom_tags.team': fixed('orders'),
  },
  [PERSONAL]: {
    cluster_type: fixed('all-purpose'),
    spark_version: fixed('17.3.x-scala2.13'),
    node_type_id: fixed('n2-standard-4'),
    autotermination_minutes: { type: 'range', maxValue: 60, defaultValue: 30 },
    'gcp_attributes.availability': fixed('PREEMPTIBLE_WITH_FALLBACK_GCP'),
    'gcp_attributes.first_on_demand': fixed(1),
    data_security_mode: fixed('SINGLE_USER'),
    'custom_tags.team': fixed('orders'),
  },
};

function loadPolicy(fileName) {
  return JSON.parse(fs.readFileSync(path.join(policiesDir, fileName), 'utf8'));
}

test('AC1: policies/ holds exactly one file per source policy', () => {
  assert.deepStrictEqual(fs.readdirSync(policiesDir).sort(), EXPECTED_FILES);
});

test('AC1: each policy is valid JSON and its name matches the file name', () => {
  for (const fileName of EXPECTED_FILES) {
    const policy = loadPolicy(fileName);
    assert.equal(policy.name, path.basename(fileName, '.json'), fileName);
  }
});

test('AC2: node_type_id (and driver_node_type_id where the source sets it) is n2-standard-4', () => {
  const job = loadPolicy(`${JOB}.json`);
  const personal = loadPolicy(`${PERSONAL}.json`);
  assert.deepStrictEqual(job.definition.node_type_id, fixed('n2-standard-4'));
  assert.deepStrictEqual(job.definition.driver_node_type_id, fixed('n2-standard-4'));
  assert.deepStrictEqual(personal.definition.node_type_id, fixed('n2-standard-4'));
  assert.equal(personal.definition.driver_node_type_id, undefined);
});

test('AC3: no azure_ key and no Standard_ machine type at any depth', () => {
  const problems = [];
  const walk = (node, where) => {
    if (typeof node === 'string') {
      if (node.startsWith('Standard_')) problems.push(`${where}: value ${node}`);
    } else if (Array.isArray(node)) {
      node.forEach((item, i) => walk(item, `${where}[${i}]`));
    } else if (node && typeof node === 'object') {
      for (const [key, value] of Object.entries(node)) {
        if (key.startsWith('azure_')) problems.push(`${where}: key ${key}`);
        walk(value, `${where}.${key}`);
      }
    }
  };
  for (const fileName of EXPECTED_FILES) walk(loadPolicy(fileName), fileName);
  assert.deepStrictEqual(problems, []);
});

test('AC3+AC4: every rule matches the expected GCP translation exactly', () => {
  for (const [name, expected] of Object.entries(EXPECTED_DEFINITIONS)) {
    assert.deepStrictEqual(loadPolicy(`${name}.json`).definition, expected, name);
  }
});
