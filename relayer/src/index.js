// Kali Web3 Faucet — gasless claim relayer (Cloudflare Worker)
//
// POST /claim  { address, turnstileToken }  ->  { hash }
// GET  /health                              ->  { relayer, balanceEth, isRelayer, chainId, faucet }
//
// Flow: verify Cloudflare Turnstile -> check the recipient on-chain (simulate claimFor) ->
// send claimFor(recipient) from the relayer wallet, which pays the gas.
// The contract enforces cooldown, daily cap, pause and EOA-only recipients, so this server
// never decides who gets ETH on its own: it only pays gas for claims the contract accepts.
//
// Secrets (wrangler secret put):  RELAYER_PRIVATE_KEY, TURNSTILE_SECRET, RPC_URL
// Vars (wrangler.toml [vars]):     FAUCET_ADDRESS, CHAIN_ID, ALLOWED_ORIGINS, MIN_RELAYER_BALANCE_ETH

import {
  createPublicClient, createWalletClient, http, parseAbi, isAddress, getAddress,
  formatEther, parseEther, BaseError, ContractFunctionRevertedError,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";

const ABI = parseAbi([
  "function claimFor(address recipient)",
  "function isRelayer(address) view returns (bool)",
  "error NotOwner()",
  "error FaucetPaused()",
  "error FaucetNotPaused()",
  "error CooldownActive(uint256 availableAt)",
  "error DailyCapReached(uint256 resetsAt)",
  "error InsufficientBalance()",
  "error InvalidAmount()",
  "error InvalidRecipient()",
  "error TransferFailed()",
  "error ContractCallerNotAllowed()",
  "error SignatureRequired()",
  "error SignatureNotEnabled()",
  "error SignatureExpired(uint256 deadline)",
  "error InvalidSignature()",
  "error NotRelayer()",
  "error RecipientNotEOA()",
  "error ReentrancyGuardReentrantCall()",
]);

const TURNSTILE_VERIFY = "https://challenges.cloudflare.com/turnstile/v0/siteverify";

function json(body, status, headers) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...headers },
  });
}

function corsFor(request, env) {
  const origin = request.headers.get("Origin") || "";
  const allowed = String(env.ALLOWED_ORIGINS || "").split(",").map((s) => s.trim()).filter(Boolean);
  const ok = allowed.includes(origin);
  const headers = ok ? {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type",
    "Access-Control-Max-Age": "86400",
    "Vary": "Origin",
  } : { "Vary": "Origin" };
  return { ok, headers, allowedHosts: allowed.map((o) => { try { return new URL(o).hostname; } catch { return ""; } }) };
}

function clients(env) {
  const chainId = Number(env.CHAIN_ID);
  const chain = {
    id: chainId, name: "faucet-chain",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
    rpcUrls: { default: { http: [env.RPC_URL] } },
  };
  const transport = http(env.RPC_URL);
  const account = privateKeyToAccount(env.RELAYER_PRIVATE_KEY);
  return {
    chainId, account,
    publicClient: createPublicClient({ chain, transport }),
    walletClient: createWalletClient({ chain, transport, account }),
  };
}

// Readable Indonesian messages for contract errors
function explain(name, args) {
  switch (name) {
    case "CooldownActive": {
      const t = new Date(Number(args?.[0] ?? 0) * 1000);
      return `Alamat ini masih cooldown. Bisa claim lagi ${t.toISOString().replace("T", " ").slice(0, 16)} UTC.`;
    }
    case "DailyCapReached": return "Kuota claim hari ini sudah habis. Dibuka lagi pukul 07:00 WIB.";
    case "FaucetPaused": return "Faucet sedang di-pause oleh owner.";
    case "InsufficientBalance": return "Saldo faucet habis.";
    case "RecipientNotEOA": return "Alamat penerima harus wallet biasa, bukan kontrak.";
    case "InvalidRecipient": return "Alamat penerima tidak valid.";
    case "NotRelayer": return "Relayer belum disetujui owner faucet.";
    case "TransferFailed": return "Wallet penerima menolak ETH.";
    default: return null;
  }
}

function revertInfo(err) {
  if (err instanceof BaseError) {
    const r = err.walk((e) => e instanceof ContractFunctionRevertedError);
    if (r instanceof ContractFunctionRevertedError) return { name: r.data?.errorName, args: r.data?.args };
  }
  return null;
}

async function verifyTurnstile(env, token, ip, allowedHosts) {
  if (!token || typeof token !== "string" || token.length > 2048) return { ok: false, why: "missing" };
  const form = new FormData();
  form.append("secret", env.TURNSTILE_SECRET);
  form.append("response", token);
  if (ip) form.append("remoteip", ip);
  const res = await fetch(TURNSTILE_VERIFY, { method: "POST", body: form });
  const out = await res.json().catch(() => ({}));
  if (!out.success) return { ok: false, why: (out["error-codes"] || []).join(",") || "failed" };
  // Only accept tokens solved on our own pages
  if (out.hostname && allowedHosts.length && !allowedHosts.includes(out.hostname)) return { ok: false, why: "hostname" };
  return { ok: true };
}

async function handleClaim(request, env, cors) {
  let body;
  try { body = await request.json(); } catch { return json({ error: "Permintaan tidak valid." }, 400, cors.headers); }

  const raw = String(body?.address || "").trim();
  if (!isAddress(raw, { strict: false })) return json({ error: "Alamat wallet tidak valid." }, 400, cors.headers);
  const recipient = getAddress(raw);

  const ts = await verifyTurnstile(env, body?.turnstileToken, request.headers.get("CF-Connecting-IP"), cors.allowedHosts);
  if (!ts.ok) return json({ error: "Verifikasi anti-bot gagal. Muat ulang verifikasinya lalu coba lagi." }, 403, cors.headers);

  const { chainId, account, publicClient, walletClient } = clients(env);

  // Network guard: never send unless the RPC is the chain we expect
  const rpcChain = await publicClient.getChainId();
  if (rpcChain !== chainId) return json({ error: "Relayer salah jaringan. Hubungi admin." }, 503, cors.headers);

  const balance = await publicClient.getBalance({ address: account.address });
  const minBal = parseEther(String(env.MIN_RELAYER_BALANCE_ETH || "0.002"));
  if (balance < minBal) return json({ error: "Relayer kehabisan gas. Coba lagi nanti, atau claim dengan gas sendiri." }, 503, cors.headers);

  // Simulate first: if the contract would refuse, no gas is spent
  let request_;
  try {
    const sim = await publicClient.simulateContract({
      address: env.FAUCET_ADDRESS, abi: ABI, functionName: "claimFor", args: [recipient], account,
    });
    request_ = sim.request;
  } catch (err) {
    const r = revertInfo(err);
    const msg = r && explain(r.name, r.args);
    if (msg) return json({ error: msg, code: r.name }, 409, cors.headers);
    console.error("simulate failed", err?.shortMessage || err?.message);
    return json({ error: "Claim tidak bisa diproses sekarang." }, 502, cors.headers);
  }

  // Send; retry once on a nonce clash from a concurrent request
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      const hash = await walletClient.writeContract(request_);
      return json({ hash, recipient }, 200, cors.headers);
    } catch (err) {
      const m = String(err?.shortMessage || err?.message || "").toLowerCase();
      if (attempt === 0 && (m.includes("nonce") || m.includes("replacement"))) continue;
      console.error("send failed", err?.shortMessage || err?.message);
      return json({ error: "Gagal mengirim transaksi. Coba lagi sebentar lagi." }, 502, cors.headers);
    }
  }
}

async function handleHealth(env, cors) {
  const { chainId, account, publicClient } = clients(env);
  const [balance, approved, rpcChain] = await Promise.all([
    publicClient.getBalance({ address: account.address }),
    publicClient.readContract({ address: env.FAUCET_ADDRESS, abi: ABI, functionName: "isRelayer", args: [account.address] }),
    publicClient.getChainId(),
  ]);
  return json({
    relayer: account.address, balanceEth: formatEther(balance), isRelayer: approved,
    chainId: rpcChain, expectedChainId: chainId, faucet: env.FAUCET_ADDRESS,
  }, 200, cors.headers);
}

export default {
  async fetch(request, env) {
    const cors = corsFor(request, env);
    if (request.method === "OPTIONS") return new Response(null, { status: cors.ok ? 204 : 403, headers: cors.headers });

    const { pathname } = new URL(request.url);
    try {
      if (pathname === "/health" && request.method === "GET") return await handleHealth(env, cors);
      if (pathname === "/claim" && request.method === "POST") {
        if (!cors.ok) return json({ error: "Asal permintaan tidak diizinkan." }, 403, cors.headers);
        return await handleClaim(request, env, cors);
      }
      return json({ error: "Tidak ditemukan." }, 404, cors.headers);
    } catch (err) {
      console.error("relayer error", err?.shortMessage || err?.message);
      return json({ error: "Relayer sedang bermasalah." }, 500, cors.headers);
    }
  },
};
