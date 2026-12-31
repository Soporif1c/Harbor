// Test-only SSH peer over stdin/stdout. Does not listen on a network port.
const { Server, utils } = require('../../.build/fixture/node_modules/ssh2')
const { Duplex } = require('node:stream')
const fs = require('node:fs')
const read = name => fs.readFileSync(process.argv[2] + '/' + name)
const pub = utils.parseKey(read('client.pub'))
const peer = new Server({hostKeys:[read('server')]}, client => {
  client.on('authentication', auth => {
    if (auth.method !== 'publickey' || !pub.getPublicSSH().equals(auth.key.data)) return auth.reject()
    if (auth.signature && pub.verify(auth.blob,auth.signature) !== true) return auth.reject()
    auth.accept()
  })
  client.on('ready', () => client.on('session', accept => {
    const session = accept()
    session.on('pty', accept => accept())
    session.on('shell', accept => {
      const channel = accept()
      channel.on('data', data => {
        if (data.includes(100)) process.exit(0) // Simulate transport loss on "d".
        if (data.includes(113)) { channel.exit(0); channel.end() } // "q" exits normally.
      })
    })
    session.on('exec', (accept, reject, info) => {
      if (info.command !== 'sh -s' && info.command !== 'printf harbor-preset') return reject()
      // The fixture only returns a fixed sample. It never evaluates client commands.
      const channel = accept()
      if (info.command === 'printf harbor-preset') {
        channel.write('preset-ok\n')
        channel.exit(0)
        channel.end()
        return
      }
      let query = ''
      channel.on('data', data => { if (query.length < 8192) query += data.toString() })
      channel.on('end', () => {
        let reply = 'HBRSTAT 37 61 48 92251\n'
        if (query.includes('/proc/net/dev')) reply += 'NET 4096 2048\nPID CPU\n2 test\n'
        if (query.startsWith('docker ps ')) reply = 'a'.repeat(64) + ' web running\nHARBOR_OK\n'
        if (query.includes('systemctl list-units ')) reply = 'web.service loaded active running Web\nHARBOR_OK\n'
        if (/^(docker logs |journalctl )/.test(query)) reply = 'sample log\n'
        channel.write(reply)
        channel.exit(0)
        channel.end()
      })
    })
    session.on('sftp', accept => {
      const sftp = accept()
      sftp.on('REALPATH', (id,path) => {
        const dir = path.startsWith('/') ? path : '/demo'
        sftp.name(id,[{filename:dir,longname:dir,attrs:{}}])
      })
      sftp.on('OPENDIR', id => sftp.handle(id,Buffer.from('test')))
      sftp.on('READDIR', id => sftp.status(id,1))
      sftp.on('CLOSE', id => sftp.status(id,0))
      sftp.on('end', () => sftp.end())
    })
  }))
})
peer.injectSocket(Duplex.from({readable:process.stdin,writable:process.stdout}))
