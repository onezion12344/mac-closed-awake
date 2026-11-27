#!/usr/bin/env node
// Copies the Ed25519 public key from license.js into Sources/MCACore/Licence.swift.
//
// Only the public key is copied. The private key never leaves scripts/.env.
// Run this after rotating the signing key: `node scripts/sync-licence-key.js`.
const fs = require('fs')
const path = require('path')

const root = path.resolve(__dirname, '..')
const licenceJs = fs.readFileSync(path.join(root, 'license.js'), 'utf8')
const match = licenceJs.match(/-----BEGIN PUBLIC KEY-----([\s\S]*?)-----END PUBLIC KEY-----/)
if (!match) {
  console.error('No Ed25519 public key found in license.js')
  process.exit(1)
}

const body = match[1].replace(/\s+/g, '')
const der = Buffer.from(body, 'base64')
const prefix = Buffer.from('302a300506032b6570032100', 'hex')
if (der.length !== prefix.length + 32 || !der.subarray(0, prefix.length).equals(prefix)) {
  console.error('license.js does not contain a valid Ed25519 SubjectPublicKeyInfo')
  process.exit(1)
}

const file = path.join(root, 'Sources/MCACore/Licence.swift')
const swift = fs.readFileSync(file, 'utf8')
const declaration = /private static let publicKeyDER = "[^"]*"/
if (!declaration.test(swift)) {
  console.error('publicKeyDER declaration not found in Licence.swift')
  process.exit(1)
}
fs.writeFileSync(file, swift.replace(declaration, `private static let publicKeyDER = "${body}"`))
console.log('Synced Ed25519 public key into Sources/MCACore/Licence.swift')
