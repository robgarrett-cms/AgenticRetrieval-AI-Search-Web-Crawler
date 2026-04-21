// Azure Function: POST /api/token
// Exchanges the Direct Line secret for a short-lived token.
// Keeps the secret server-side so the browser never sees it.

module.exports = async function (context, req) {
  const secret = process.env.DIRECT_LINE_SECRET;
  if (!secret) {
    context.res = { status: 500, body: { error: "DIRECT_LINE_SECRET not configured" } };
    return;
  }

  // GCC Direct Line endpoint (change for commercial if needed)
  const domain = process.env.DIRECT_LINE_DOMAIN || "https://directline.botframework.us/v3/directline";

  try {
    const response = await fetch(`${domain}/tokens/generate`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${secret}`,
        "Content-Type": "application/json",
      },
    });

    if (!response.ok) {
      const text = await response.text();
      context.res = { status: response.status, body: { error: `Token generation failed: ${text}` } };
      return;
    }

    const data = await response.json();
    context.res = {
      status: 200,
      headers: { "Content-Type": "application/json" },
      body: data, // { conversationId, token, expires_in }
    };
  } catch (err) {
    context.res = { status: 500, body: { error: err.message } };
  }
};
