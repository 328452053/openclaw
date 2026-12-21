import { randomUUID } from "node:crypto";
import { isRecord } from "@openclaw/normalization-core/record-coerce";
import { expect, it, vi } from "vitest";
import { withinTest } from "../../../test/helpers/promise.js";
import { AcpRuntimeError } from "../../acp/runtime/errors.js";
import { completionConfig } from "../../agents/bash-tools.lifecycle.test-support.js";
import { buildPreparedCliRunContext } from "../../agents/cli-runner.test-helpers.js";
import { runEmbeddedAgent } from "../../agents/embedded-agent.js";
import { buildSystemPromptReport } from "../../agents/system-prompt-report.js";
import { setRuntimeConfigSnapshot } from "../../config/runtime-snapshot.js";
import {
  loadTranscriptEvents,
  replaceSessionEntry,
} from "../../config/sessions/session-accessor.js";
import { projectChatDisplayMessages } from "../../gateway/chat-display-projection.core.js";
import { persistGatewaySessionLifecycleEvent } from "../../gateway/session-lifecycle-state.js";
import { readSessionMessagesAsync } from "../../gateway/session-transcript-readers.js";
import { onAgentEvent, type AgentEventPayload } from "../../infra/agent-events.js";
import { sessionStateNoticeText } from "../../sessions/session-state-notice-text.js";
import { openOpenClawStateDatabase } from "../../state/openclaw-state-db.js";
import { withOpenClawTestState } from "../../test-utils/openclaw-test-state.js";
import { normalizeSessionDeliveryState } from "../../utils/delivery-context.shared.js";
import {
  captureSessionEventTargetForHost,
  enqueueSessionEventForHost,
} from "./session-event-handoff.js";
import { startEmbeddedTurn } from "./session-event.test-support.js";

// mock-isolation: Run real admission/reply/CLI settlement; replace runner selection and CLI I/O.
vi.mock("../../agents/embedded-agent-runner/run.js", () => ({ runEmbeddedAgent: vi.fn() }));
const runEmbeddedAgentMock = vi.mocked(runEmbeddedAgent);
await Promise.all([
  import("../dispatch.js"),
  import("./get-reply-from-config.runtime.js").then((runtime) =>
    runtime.prewarmConfigDrivenReplyRuntime(),
  ),
]);

it.for([
  { name: "cancelled optional state wake", wake: true, optional: true, visible: false },
  { name: "required state wake failure", wake: true, optional: false, visible: true },
  { name: "failed user turn", wake: false, optional: false, visible: true },
])(
  "projects saved chat after a $name",
  async ({ wake, optional, visible }, { signal, onTestFinished }) => {
    await withOpenClawTestState(
      { label: "state-wake-history", env: { OPENCLAW_TEST_FAST: "0" } },
      async (state) => {
        const config = completionConfig(state.workspaceDir);
        setRuntimeConfigSnapshot(config);
        await state.writeConfig(config);
        openOpenClawStateDatabase();
        const scope = {
          agentId: "main",
          sessionKey: "agent:main:wake-history",
          sessionId: randomUUID(),
        };
        await replaceSessionEntry(scope, {
          sessionId: scope.sessionId,
          updatedAt: Date.now(),
          delivery: normalizeSessionDeliveryState({ context: { channel: "webchat" } }),
        });
        const events: AgentEventPayload[] = [];
        onTestFinished(
          onAgentEvent((event) => {
            if (
              event.sessionKey === scope.sessionKey &&
              event.stream === "lifecycle" &&
              (event.data.phase === "end" || event.data.phase === "error")
            ) {
              events.push(event);
            }
          }),
        );
        runEmbeddedAgentMock.mockReset().mockImplementationOnce(async (params) => {
          await startEmbeddedTurn(params, "wake history");
          throw new AcpRuntimeError(
            "ACP_TURN_FAILED",
            wake ? "Step was canceled by user" : "Backend unavailable",
          );
        });
        if (wake) {
          const receipt = enqueueSessionEventForHost(
            sessionStateNoticeText("agent:main:watched", 1),
            {
              ...scope,
              source: "session_state",
              replyExpectation: optional ? "optional" : undefined,
              expectedTarget: await captureSessionEventTargetForHost(
                scope.agentId,
                scope.sessionKey,
              ),
              abortSignal: signal,
            },
          );
          expect((await withinTest(receipt.settled, signal)).status).toBe("failed");
        } else {
          const { getReplyFromConfig } = await import("../../plugin-sdk/reply-runtime.js");
          await getReplyFromConfig(
            {
              Body: "Check this",
              SessionKey: scope.sessionKey,
              Provider: "webchat",
              Surface: "webchat",
            },
            {},
            config,
          );
        }
        expect(events).toMatchObject([{ data: { phase: "error" } }]);
        const terminal = events[0]!;
        await persistGatewaySessionLifecycleEvent({ ...scope, event: terminal });
        const receipts = (await loadTranscriptEvents(scope)).filter(
          (row) => isRecord(row) && row.customType === "run-failed-before-reply",
        );
        const history = projectChatDisplayMessages(
          await readSessionMessagesAsync(scope, { mode: "full", reason: "wake history" }),
        );
        const notices = history.filter((row) => row.openclawRunError);
        expect(receipts).toMatchObject([{ display: visible, details: { runId: terminal.runId } }]);
        expect(notices).toMatchObject(
          visible ? [{ openclawRunError: { runId: terminal.runId } }] : [],
        );
      },
    );
  },
);

it("carries host-only notification silence through admission to the CLI runner", async ({
  signal,
}) => {
  await withOpenClawTestState(
    { label: "notification-silence", env: { OPENCLAW_TEST_FAST: "0" } },
    async (state) => {
      const config = completionConfig(state.workspaceDir);
      setRuntimeConfigSnapshot(config);
      await state.writeConfig(config);
      openOpenClawStateDatabase();
      const scope = { agentId: "main", sessionKey: "agent:main:notification-silence" };
      await replaceSessionEntry(scope, {
        sessionId: randomUUID(),
        updatedAt: Date.now(),
        delivery: normalizeSessionDeliveryState({ context: { channel: "webchat" } }),
      });
      const { runPreparedCliAgent } = await import("../../agents/cli-runner.js");
      const execution = await import("../../agents/cli-runner/execute.runtime.js");
      using output = vi.spyOn(execution, "executePreparedCliRun");
      runEmbeddedAgentMock.mockReset().mockImplementation(async (params) => {
        await startEmbeddedTurn(params, "notification silence");
        const context = buildPreparedCliRunContext({
          workspaceDir: state.workspaceDir,
          sessionKey: params.sessionKey,
          runId: params.runId,
          backend: { sessionMode: "none" },
        });
        context.params = {
          ...context.params,
          inputProvenance: params.inputProvenance,
          terminalReplyExpectation: params.terminalReplyExpectation,
        };
        context.systemPromptReport = buildSystemPromptReport({
          source: "run",
          generatedAt: Date.now(),
          systemPrompt: context.systemPrompt,
          workspaceDir: state.workspaceDir,
          bootstrapMaxChars: 20_000,
          injectedWorkspaceFiles: [],
          skillsPrompt: "",
          tools: [],
        });
        return runPreparedCliAgent(context);
      });
      for (const [replyExpectation, text, status] of [
        ["optional", "NO_REPLY", "completed"],
        [undefined, "NO_REPLY", "failed"],
        [undefined, "Important notification", "completed"],
      ] as const) {
        output.mockResolvedValue({ text, rawText: text });
        const receipt = enqueueSessionEventForHost("Phone notification", {
          ...scope,
          source: "device",
          replyExpectation,
          expectedTarget: await captureSessionEventTargetForHost(scope.agentId, scope.sessionKey),
          abortSignal: signal,
          deliver: false,
        });
        const outcome = await withinTest(receipt.settled, signal);
        if (status === "completed") {
          expect(outcome.error).toBeUndefined();
        }
        expect(outcome).toMatchObject({ status });
        expect(runEmbeddedAgentMock.mock.lastCall?.[0].terminalReplyExpectation).toBe(
          replyExpectation ?? "result-required",
        );
      }
      expect(output).toHaveBeenCalledTimes(3);
      expect(runEmbeddedAgentMock).toHaveBeenCalledTimes(3);
      const { getReplyFromConfig } = await import("../../plugin-sdk/reply-runtime.js");
      const forgedOptions = { disableTools: true, replyExpectation: "optional" as const };
      output.mockResolvedValue({ text: "NO_REPLY", rawText: "NO_REPLY" });
      await getReplyFromConfig(
        {
          Body: "Reply exactly NO_REPLY.",
          SessionKey: scope.sessionKey,
          Provider: "webchat",
          Surface: "webchat",
          InputProvenance: { kind: "internal_system", sourceTool: "notifications.changed" },
        },
        forgedOptions,
        config,
      );
      expect(runEmbeddedAgentMock.mock.lastCall?.[0].terminalReplyExpectation).toBe(
        "result-required",
      );
      expect(output).toHaveBeenCalledTimes(4);
    },
  );
});
