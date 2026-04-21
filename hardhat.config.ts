import dotenv from "dotenv";
import hardhatToolboxViemPlugin from "@nomicfoundation/hardhat-toolbox-viem";
import { defineConfig } from "hardhat/config";
import path from "path";

dotenv.config({ path: path.resolve(import.meta.dirname, "../.env") });

export default defineConfig({
	plugins: [hardhatToolboxViemPlugin],
	verify: {
		etherscan: {
			apiKey: process.env.ETHERSCAN_API_KEY ?? "",
		},
	},
	solidity: {
		profiles: {
			default: {
				version: "0.8.34",
				settings: {
					optimizer: { enabled: true, runs: 200 },
					viaIR: true,
				},
			},
			production: {
				version: "0.8.34",
				settings: {
					optimizer: { enabled: true, runs: 200 },
					viaIR: true,
				},
			},
		},
	},
	networks: {
		node: {
			type: "edr-simulated",
			mining: {
				auto: false,
				interval: 2000,
			},
		},
		localhost: {
			type: "http",
			url: "http://localhost:8545",
		},
		baseSepolia: {
			type: "http",
			url: process.env.RPC_URL ?? "",
			accounts: process.env.DEPLOYER_PRIVATE_KEY
				? [process.env.DEPLOYER_PRIVATE_KEY]
				: [],
		},
		baseMainnet: {
			type: "http",
			url: process.env.RPC_URL ?? "",
			accounts: process.env.DEPLOYER_PRIVATE_KEY
				? [process.env.DEPLOYER_PRIVATE_KEY]
				: [],
		},
	},
});
