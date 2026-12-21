const fs = require('fs')
const { members, auth } = JSON.parse(fs.readFileSync('config0.json'))
const seeds = members.join(',')
const uri = 'mongodb://logger:' + auth.logger + '@' + seeds +
    '/logs?replicaSet=rs0&authSource=admin&w=majority&wtimeoutMS=4000&serverSelectionTimeoutMS=2000&retryWrites=true'
const direct = (host, user) => new Mongo('mongodb://' + user + ':' + auth[user] + '@' + host +
    '/admin?directConnection=true&serverSelectionTimeoutMS=1500&readPreference=secondaryPreferred')
const check = (ok, label) => { if (!ok) throw new Error(label) }

function until(label, fn) {
    const end = Date.now() + 40000
    while (Date.now() < end) {
        try { if (fn()) return } catch (error) { /* election or recovery */ }
        sleep(300)
    }
    throw new Error('Timed out waiting for ' + label)
}

function node(op, i) {
    if (fs.existsSync('done')) fs.unlinkSync('done')
    fs.writeFileSync('next', op + ' ' + i + '\n')
    fs.renameSync('next', 'request')
    until('host ' + op, () => fs.existsSync('done'))
}

function runTest() {
    const conn = new Mongo(uri)
    const logs = conn.getDB('logs').events
    const primary = () => members.indexOf(conn.getDB('admin').hello().primary)
    const put = id => logs.insertOne({ _id: id, message: 'test' }).acknowledged
    const readLogs = () => direct(members[primary()], 'admin').getDB('logs').events
    const status = i => direct(members[i], 'monitor').getDB('admin').runCommand({ replSetGetStatus: 1 })
    const ready = i => status(i).members.filter(m => m.health === 1 && m.stateStr === 'SECONDARY').length === 2
    const first = primary()
    check(first >= 0, 'Primary missing')
    until('replication', () => ready(first))
    let denied = 0
    try { new Mongo('mongodb://' + members[first] + '/?directConnection=true').getDB('logs').events.findOne() }
    catch (e) { if (e.code === 13) denied++ }
    try { conn.getDB('admin').runCommand({ replSetGetStatus: 1 }) }
    catch (e) { if (e.code === 13) denied++ }
    try { logs.deleteOne({ _id: 'forbidden' }) } catch (e) { if (e.code === 13) denied++ }
    try { logs.findOne() } catch (e) { if (e.code === 13) denied++ }
    check(denied === 4 && put('before'), 'Authentication or initial majority write')
    print('PASS insert-only account, anonymous and admin operations denied, majority write acknowledged')

    const start = Date.now()
    node('stop', first)
    until('same driver write on new primary', () => put('after'))
    const next = primary()
    check(next !== first && next >= 0 && readLogs().findOne({ _id: 'before' }), 'Missing acknowledged data')
    print('PASS primary election, same driver writes after ' + ((Date.now() - start) / 1000) + 's')
    node('start', first)
    until('old primary rejoin', () => ready(next) && status(first).myState === 2 &&
        direct(members[first], 'admin').getDB('logs').events.findOne({ _id: 'after' }))
    print('PASS original database rejoined as secondary and caught up')

    const others = [0, 1, 2].filter(i => i !== next)
    node('stop', others[0])
    check(put('single-failure') && primary() === next, 'Secondary failure changed primary')
    node('stop', others[1])
    const survivor = direct(members[next], 'monitor').getDB('admin')
    until('stepdown after loss of majority', () => !survivor.hello().isWritablePrimary)
    let rejected = false
    try { put('no-quorum') } catch (e) { rejected = true }
    check(rejected, 'Unexpected acknowledgement without quorum')
    node('start', others[0])
    node('start', others[1])
    until('quorum recovery', () => ready(primary()))
    check(put('restored') && readLogs().countDocuments({}) === 4, 'Document count changed after recovery')
    print('PASS secondary failure, no majority writes with one member, recovery')
}

try {
    runTest()
} catch (error) {
    print('FAIL ' + (error.code || error.name) + ': ' + String(error.message).replace(/mongodb:\/\/[^@]+@/g, 'mongodb://***@'))
    quit(1)
}
