// Loopback-only test fixture. It implements an empty SFTP root and returns a
// fixed terminal message. It never evaluates commands or opens local files.
const { Server, utils } = require('ssh2')
const readline = require('node:readline')
const input = readline.createInterface({ input: process.stdin })
input.once('close', () => process.exit())
input.once('line', password => {
    const host = utils.generateKeyPairSync('ed25519')
    const server = new Server({ hostKeys: [host.private] }, client => {
        client.on('error', () => client.end())
        client.on('authentication', auth => {
            if (auth.username === 'keyonly') {
                auth.reject(['publickey'])
            } else if (auth.method === 'password' && auth.username === 'tester' && auth.password === password) {
                auth.accept()
            } else {
                auth.reject(['password'])
            }
        })
        client.on('session', accept => {
            const session = accept()
            session.on('pty', allow => allow())
            session.on('exec', allow => {
                const stream = allow()
                stream.write('Cairn terminal connected\r\n')
                stream.exit(0)
                stream.end()
            })
            session.on('sftp', allow => {
                const sftp = allow()
                const attrs = { mode: 0o40755 }
                sftp.on('REALPATH', id => sftp.name(id, [{filename:'/', longname:'/', attrs}]))
                sftp.on('LSTAT', id => sftp.attrs(id, attrs))
                sftp.on('OPENDIR', id => sftp.handle(id, Buffer.from('directory')))
                sftp.on('READDIR', id => sftp.status(id, 1))
                sftp.on('CLOSE', id => sftp.status(id, 0))
            })
        })
    })
    server.listen(0, '127.0.0.1', () => {
        const previous = utils.generateKeyPairSync('ed25519')
        process.stdout.write([server.address().port, previous.public.trim(), host.public.trim()].join('\n') + '\n')
    })
})
