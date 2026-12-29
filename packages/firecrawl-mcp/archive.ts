import { createRequire } from "node:module";
import path from "node:path";

import { FILE_LIMIT } from "./limits.ts";

const require = createRequire(import.meta.url);
interface Element extends Tag {
  children: (Element | string)[];
}
interface Parser {
  close(): void;
  on(event: "opentag", handler: (tag: Tag) => void): void;
  on(
    event: "cdata" | "closetag" | "doctype" | "text",
    handler: (text: string) => void,
  ): void;
  write(text: string): Parser;
}
interface Tag {
  attributes: Record<string, string>;
  name: string;
}
const { SaxesParser }: { SaxesParser: new () => Parser } = require("saxes");
type Files = Record<string, Uint8Array>;

const {
  unzipSync,
}: {
  unzipSync(
    body: Uint8Array,
    options: {
      filter: (entry: { name: string; originalSize: number }) => boolean;
    },
  ): Files;
} = require("fflate");

const decoder = new TextDecoder("utf-8", { fatal: true });
const local = (name: string) => name.slice(name.lastIndexOf(":") + 1);

export function textDocument(body: Uint8Array) {
  const text = decoder.decode(body);
  if (text.includes("\0")) throw new Error("binary");

  if (text.trimStart().startsWith("<")) {
    const root = xml(text);

    if (root.name.toLowerCase() === "svg") {
      return { content: content(root, " "), processor: "svg-text" };
    }
  }

  return { content: text, processor: "utf8" };
}

function chapters(files: Files) {
  const container = read(files, "META-INF/container.xml");

  const bookPath = [...descendants(container, "rootfile")][0]?.attributes[
    "full-path"
  ];

  if (!bookPath) throw new Error("missing_part");
  const book = read(files, bookPath);
  const links = new Map<string, string>();

  for (const { attributes } of descendants(book, "item")) {
    const { href, id } = attributes;
    if (id && href) links.set(id, href);
  }

  return Array.from(descendants(book, "itemref"), ({ attributes }) => {
    const link = links.get(attributes["idref"] ?? "");
    if (!link) throw new Error("missing_part");

    const name = path.posix.join(
      path.posix.dirname(bookPath),
      decodeURIComponent(link),
    );

    return [name, content(read(files, name), " ")];
  });
}

function content(root: Element, separator = ""): string {
  return root.children
    .map((child) =>
      typeof child === "string" ? child : content(child, separator),
    )
    .join(separator);
}

function* descendants(root: Element, name: string): Generator<Element> {
  for (const child of root.children) {
    if (typeof child === "string") continue;
    if (child.name === name) yield child;
    yield* descendants(child, name);
  }
}

function read(files: Files, name: string) {
  const bytes = files[name];
  if (!(bytes instanceof Uint8Array)) throw new TypeError("missing_part");
  return xml(decoder.decode(bytes));
}

function sheet(root: Element, strings: string[]) {
  return Array.from(descendants(root, "row"), (row) =>
    Array.from(descendants(row, "c"), (cell) => {
      const type = cell.attributes["t"];
      const value = [...descendants(cell, "v")][0];
      let text = value ? content(value) : "";

      if (type === "s") {
        const shared = strings[Number(text)];

        if (shared === undefined || text === "") {
          throw new Error("invalid_cell");
        }

        text = shared;
      } else if (type === "inlineStr") {
        text = content(cell);
      }

      return [cell.attributes["r"], text];
    }),
  );
}

function unzip(body: Uint8Array) {
  const names = new Set<string>();
  let size = 0;
  return unzipSync(body, {
    filter({ name, originalSize }) {
      if (name === "__proto__" || names.size >= 2048 || names.has(name)) {
        throw new Error("archive_entries");
      }

      names.add(name);
      size += originalSize;
      if (size > FILE_LIMIT) throw new Error("archive_size");

      if (name.toLowerCase().endsWith("vbaproject.bin")) {
        throw new Error("macros");
      }

      return true;
    },
  });
}

function xml(text: string) {
  const parser = new SaxesParser();
  const stack: Element[] = [];
  let root: Element | undefined;
  let nodes = 0;
  parser.on("doctype", () => {
    throw new Error("unsafe_xml");
  });
  parser.on("opentag", ({ attributes, name }) => {
    if (++nodes > 250_000 || stack.length >= 128) throw new Error("xml_limit");
    const child: Element = { attributes, children: [], name: local(name) };
    root ??= child;
    stack.at(-1)?.children.push(child);
    stack.push(child);
  });
  parser.on("closetag", () => {
    stack.pop();
  });

  const append = (value: string) => {
    stack.at(-1)?.children.push(value);
  };

  parser.on("text", append);
  parser.on("cdata", append);
  parser.write(text).close();
  if (!root) throw new Error("unsafe_xml");
  return root;
}

const formats = new Map([
  ["docx", /^word\/document\.xml$/],
  ["pptx", /^ppt\/slides\/slide\d+\.xml$/],
  ["xlsx", /^xl\/worksheets\/sheet\d+\.xml$/],
]);

export function archive(body: Uint8Array) {
  const files = unzip(body);
  const mime = decoder.decode(files["mimetype"]);

  if (mime === "application/epub+zip") {
    return { content: chapters(files), processor: "epub" };
  }

  if (
    /^application\/vnd\.oasis\.opendocument\.(text|spreadsheet|presentation)$/.test(
      mime,
    )
  ) {
    return {
      content: [["content", content(read(files, "content.xml"), " ")]],
      processor: mime,
    };
  }

  read(files, "[Content_Types].xml");

  const strings = files["xl/sharedStrings.xml"]
    ? Array.from(
        descendants(read(files, "xl/sharedStrings.xml"), "si"),
        (item) => content(item),
      )
    : [];

  for (const [processor, pattern] of formats) {
    const names = Object.keys(files).filter((name) => pattern.test(name));
    if (names.length === 0) continue;
    names.sort((a, b) => a.localeCompare(b, "en", { numeric: true }));

    const parts = names.map((name) => {
      const root = read(files, name);
      return [
        name,
        processor === "xlsx"
          ? sheet(root, strings)
          : Array.from(descendants(root, "p"), (p) => content(p)),
      ];
    });

    return { content: parts, processor };
  }

  throw new Error("unsupported_archive");
}
