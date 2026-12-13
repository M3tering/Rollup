use anyhow::{ensure, Context, Result};
use sp1_sdk::blocking::{ProveRequest, Prover, ProverClient};
use sp1_sdk::{Elf, HashableKey, ProvingKey, SP1Stdin};
use std::{env, fs, path::PathBuf};

fn main() -> Result<()> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    ensure!(
        args.len() == 2 || (args.len() == 3 && args[2] == "--execute"),
        "usage: prove-rollup-genesis ELF SNAPSHOT_DIRECTORY [--execute]"
    );
    let dir = PathBuf::from(&args[1]);
    let snapshot: serde_json::Value =
        serde_json::from_slice(&fs::read(dir.join("snapshot.json"))?)?;
    let values = snapshot["publicValues"]
        .as_str()
        .context("missing publicValues")?;
    let expected = hex::decode(values.strip_prefix("0x").context("invalid publicValues")?)?;
    let elf = Elf::from(fs::read(&args[0])?);
    let mut stdin = SP1Stdin::new();
    stdin.write_slice(&fs::read(dir.join("witness.rlp"))?);
    if args.len() == 3 {
        let client = ProverClient::builder().light().build();
        let (values, _) = client.execute(elf, stdin).run()?;
        ensure!(
            values.as_slice() == expected,
            "executed guest differs from constructor state"
        );
        return Ok(());
    }
    let client = ProverClient::builder().cpu().build();
    let pk = client.setup(elf)?;
    eprintln!(
        "Genesis program verification key: {}",
        pk.verifying_key().bytes32()
    );
    let proof = client.prove(&pk, stdin).groth16().run()?;
    client.verify(&proof, pk.verifying_key(), None)?;
    ensure!(
        proof.public_values.as_slice() == expected,
        "proof differs from constructor state"
    );
    fs::write(
        dir.join("proof.hex"),
        format!("0x{}", hex::encode(proof.bytes())),
    )?;
    Ok(())
}
