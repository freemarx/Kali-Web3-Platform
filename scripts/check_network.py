
import os
from dotenv import load_dotenv
from web3 import Web3

load_dotenv()

rpc_url = os.getenv("RPC_URL")
wallet = os.getenv("WALLET_ADDRESS")

if not rpc_url or not wallet:
    raise SystemExit("ERROR: RPC_URL or WALLET_ADDRESS missing in .env")

w3 = Web3(Web3.HTTPProvider(rpc_url, request_kwargs={"timeout": 15}))

if not w3.is_connected():
    raise SystemExit("ERROR: Cannot connect to Ethereum RPC")

chain_id = w3.eth.chain_id

if chain_id != 11155111:
    raise SystemExit(f"WRONG NETWORK! Chain ID: {chain_id}")

wallet = Web3.to_checksum_address(wallet)

balance = w3.eth.get_balance(wallet)
eth_balance = w3.from_wei(balance, "ether")

print("\n===== KALI WEB3 PLATFORM =====")
print("RPC Connection : ONLINE")
print("Network        : Ethereum Sepolia")
print("Chain ID       :", 11155111)
print("Wallet         :", wallet)
print("ETH Balance    :", eth_balance)
print("================================")
