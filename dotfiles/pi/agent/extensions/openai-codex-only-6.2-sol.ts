import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
	pi.registerProvider("openai-codex", {
		models: [
			{
				id: "gpt-6.2-sol",
				name: "GPT-6.2 Sol",
				api: "openai-codex-responses",
				baseUrl: "https://chatgpt.com/backend-api",
				reasoning: true,
				input: ["text", "image"],
				cost: {
					input: 2,
					output: 10,
					cacheRead: 0.1,
					cacheWrite: 2.5,
					tiers: [
						{
							inputTokensAbove: 272000,
							input: 4,
							output: 15,
							cacheRead: 0.2,
							cacheWrite: 5,
						},
					],
				},
				contextWindow: 500000,
				maxTokens: 128000,
				thinkingLevelMap: {
					off: null,
					minimal: null,
					low: null,
					medium: "medium",
					high: null,
					xhigh: null,
					max: null,
				},
				compat: {
					supportsOpenAIGrammarTools: true,
					supportsAdditionalTools: true,
					supportsToolSearch: true,
					supportsMidConvoSystemMessages: true,
					supportsMidConvoEffort: true,
				},
				inputLimits: {
					images: {
						resize: {
							maxWidth: 2000,
							maxHeight: 2000,
							maxBytes: 4718592,
							jpegQuality: 80,
						},
					},
				},
			},
		],
	});
}
