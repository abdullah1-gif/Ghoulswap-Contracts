
require("@nomicfoundation/hardhat-toolbox");
require("dotenv").config({
  path: require("path").join(
    __dirname,
    "../hts-test-token/.env"
  )
});

const rawKey = process.env.OPERATOR_KEY?.trim();

if (!rawKey) {
  throw new Error("OPERATOR_KEY missing from hts-test-token/.env");
}

const privateKey = rawKey.startsWith("0x")
  ? rawKey
  : `0x${rawKey}`;

module.exports = {
  solidity: "0.8.28",

  networks: {
    hederaTestnet: {
      url: "https://testnet.hashio.io/api",
      chainId: 296,
      accounts: [privateKey]
    }
  }
};
