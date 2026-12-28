# A key of the size of the world's, made for this run.
key = :public_key.generate_key({:rsa, 1024, 65_537})
file = Path.join(System.tmp_dir!(), "edge-test-#{System.unique_integer([:positive])}.pem")
File.write!(file, :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, key)]))
Edge.Rsa.load(file)
File.rm!(file)

{:ok, _} = Task.Supervisor.start_link(name: Edge.Tasks)
ExUnit.start()
