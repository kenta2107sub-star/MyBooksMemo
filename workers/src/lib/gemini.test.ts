import { afterEach, describe, expect, it, vi } from "vitest";
import type { Env } from "../types";
import {
  generateText,
  GeminiRateLimitedError,
  GeminiRequestFailedError,
} from "./gemini";

const env: Env = {
  GEMINI_API_KEY: "dummy-key",
  WORKERS_SHARED_SECRET: "dummy-secret",
};

function partsResponse(parts: unknown[]): Response {
  return Response.json({ candidates: [{ content: { parts } }] });
}

function successfulResponse(text: string): Response {
  return partsResponse([{ text }]);
}

afterEach(() => {
  vi.restoreAllMocks();
});

describe("generateText", () => {
  it("前後の空白を除去したテキストを返す", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(successfulResponse("  応答\n"));

    await expect(generateText("prompt", env)).resolves.toBe("応答");
  });

  it("複数のpartsに分かれた応答は順につないで返す", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(
      partsResponse([{ text: "・前半" }, { text: "の続き\n" }, { text: "・後半" }]),
    );

    await expect(generateText("prompt", env)).resolves.toBe("・前半の続き\n・後半");
  });

  it("思考の要約とテキスト以外のpartsは本文に含めない", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(
      partsResponse([{ text: "考え中", thought: true }, { inlineData: {} }, null, { text: "本文" }]),
    );

    await expect(generateText("prompt", env)).resolves.toBe("本文");
  });

  it("本文のpartsが1つもない応答は失敗する", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(
      partsResponse([{ text: "考え中", thought: true }]),
    );

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRequestFailedError);
  });

  it("20,000 Unicodeコードポイントは返す", async () => {
    const text = "a".repeat(20_000);
    vi.spyOn(globalThis, "fetch").mockResolvedValue(successfulResponse(text));

    await expect(generateText("prompt", env)).resolves.toBe(text);
  });

  it("絵文字20,000個を20,000 Unicodeコードポイントとして返す", async () => {
    const text = "😀".repeat(20_000);
    vi.spyOn(globalThis, "fetch").mockResolvedValue(successfulResponse(text));

    await expect(generateText("prompt", env)).resolves.toBe(text);
  });

  it("20,001 Unicodeコードポイントは切り詰めず失敗する", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(successfulResponse("a".repeat(20_001)));

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRequestFailedError);
  });

  it("空白だけのテキストは失敗する", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(successfulResponse(" \n\t "));

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRequestFailedError);
  });

  it("想定外のJSON形式は失敗する", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(Response.json({ candidates: [] }));

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRequestFailedError);
  });

  it("JSONとして解析できない応答は失敗する", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(new Response("not-json", { status: 200 }));

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRequestFailedError);
  });

  it("429応答はレート制限エラーに変換する", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(new Response(null, { status: 429 }));

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRateLimitedError);
  });

  it("429以外の異常応答は生成失敗に変換する", async () => {
    vi.spyOn(globalThis, "fetch").mockResolvedValue(new Response(null, { status: 500 }));

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRequestFailedError);
  });

  it("通信失敗は生成失敗に変換する", async () => {
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new Error("network failure"));

    await expect(generateText("prompt", env)).rejects.toBeInstanceOf(GeminiRequestFailedError);
  });
});
