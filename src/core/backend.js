/** Memory adapter for the open Hiring project. */

/** Recognize a missing attachment from the local store. */
export function isMissingPathError(err) {
  const code = err?.code ?? err?.error?.code;
  if (typeof code === 'string' && /does_not_exist|not_found/i.test(code)) return true;
  const message = String(err?.message ?? err?.error?.message ?? '');
  return /no such file|not found|does not exist/i.test(message);
}

export function createMemoryBackend(initial = {}) {
  const data = new Map(Object.entries(initial));
  const files = new Map();
  return {
    async load(collection) {
      return data.has(collection) ? structuredClone(data.get(collection)) : null;
    },
    async save(collection, value) {
      data.set(collection, structuredClone(value));
    },
    async remove(collection) {
      data.delete(collection);
    },
    async writeFile(path, value) {
      files.set(path, value);
    },
    async readFile(path) {
      if (!files.has(path)) {
        const err = new Error(`No such file: ${path}`);
        err.code = 'subject_does_not_exist';
        throw err;
      }
      return files.get(path);
    },
    async deleteFile(path) {
      if (!files.has(path)) {
        const err = new Error(`No such file: ${path}`);
        err.code = 'subject_does_not_exist';
        throw err;
      }
      files.delete(path);
    },
    async deleteDir(path) {
      const prefix = `${path}/`;
      for (const key of [...files.keys()]) {
        if (key === path || key.startsWith(prefix)) files.delete(key);
      }
    },
    /** Test helper: inspect raw stored value. */
    peek(collection) {
      return data.get(collection) ?? null;
    },
    /** Test helper: inspect a stored file. */
    peekFile(path) {
      return files.get(path) ?? null;
    },
    async listDir(path) {
      const prefix = `${path}/`;
      return [...files.keys()]
        .filter((key) => key.startsWith(prefix) && !key.slice(prefix.length).includes('/'))
        .map((key) => ({ name: key.slice(prefix.length), size: String(files.get(key) ?? '').length || null }));
    },
    /** Test helper: list stored file paths. */
    filePaths() {
      return [...files.keys()];
    },
  };
}
