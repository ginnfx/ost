import { beforeEach, describe, expect, it, vi } from "vitest";

const queries: string[] = [];
let beginFails = false;
const dispatch = vi.fn(async () => undefined);

vi.mock("server-only", () => ({}));
vi.mock("@/lib/server/media-tasks", () => ({ dispatchMediaTask: dispatch }));
vi.mock("@/lib/server/storage", () => ({
  SupabasePrivateObjectStore: class {
    signedReadUrl = async () => "https://storage.invalid/read";
    signedUploadUrl = async () => ({
      url: "https://storage.invalid/write",
      token: "t",
    });
  },
}));
vi.mock("@/lib/server/database", () => ({
  withCurrentUser: async (
    operation: (db: unknown, userId: string) => Promise<unknown>,
  ) =>
    operation(
      {
        query: async (text: string) => {
          queries.push(text);
          if (text.includes("begin_submission_processing") && beginFails)
            throw new Error("The request could not be completed.");
          return {
            rows: [
              {
                storage_key: "key",
                media_worker_queued: 1,
                min_clip_seconds: "20",
                max_clip_seconds: "360",
                max_upload_bytes: "1",
              },
            ],
          };
        },
      },
      "user-1",
    ),
}));

const { POST } =
  await import("@/app/api/submission-uploads/[uploadId]/process/route");

const uploadId = "00000000-0000-4000-8000-000000000001";
function call() {
  return POST(
    new Request("http://localhost:3000/api", {
      method: "POST",
      headers: { origin: "http://localhost:3000" },
      body: "{}",
    }),
    { params: Promise.resolve({ uploadId }) },
  );
}
const markedFailed = () =>
  queries.some((text) => text.includes("media_worker_fail"));

beforeEach(() => {
  queries.length = 0;
  beginFails = false;
  dispatch.mockReset();
  process.env.NEXT_PUBLIC_SITE_URL = "http://localhost:3000";
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});

describe("processing dispatch (X2)", () => {
  it("never marks an upload failed when processing could not begin", async () => {
    beginFails = true;
    const response = await call();
    expect(response.status).toBe(503);
    expect(markedFailed()).toBe(false);
    expect(dispatch).not.toHaveBeenCalled();
  });

  it("marks its own upload failed when dispatch fails after beginning", async () => {
    dispatch.mockRejectedValueOnce(new Error("queue down"));
    const response = await call();
    expect(response.status).toBe(503);
    expect(markedFailed()).toBe(true);
  });
});
