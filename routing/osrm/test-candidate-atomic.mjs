import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const source = await readFile(new URL('./deploy-region-candidate.sh', import.meta.url), 'utf8');

test('candidate registry entry is staged in the target directory', () => {
  assert.match(source, /CANDIDATE_TEMP="\$\(mktemp "\$GATEWAY_DIR\/\.candidate-\$REGION_ID\.XXXXXX"\)"/);
  assert.match(source, /\}' > "\$CANDIDATE_TEMP"/);
  assert.doesNotMatch(source, /\}' > "\$CANDIDATE_FILE"/);
});

test('candidate is validated before atomic publication', () => {
  const validate = source.indexOf('node "$GATEWAY_DIR/validate-registry.mjs" "$TEMP_REGISTRY" --strict');
  const publish = source.indexOf('mv -f "$CANDIDATE_TEMP" "$CANDIDATE_FILE"');
  const ready = source.indexOf('CANDIDATE_READY=true');
  assert.ok(validate >= 0, 'strict registry validation command must exist');
  assert.ok(publish > validate, 'atomic rename must happen after strict validation');
  assert.ok(ready > publish, 'candidate must only be marked ready after publication');
});

test('failure cleanup removes staged candidate file', () => {
  assert.match(source, /rm -f "\$TEMP_REGISTRY" "\$\{CANDIDATE_TEMP:-\}"/);
});
