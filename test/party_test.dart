import 'package:flutter_test/flutter_test.dart';
import 'package:uko_mobile/core/env.dart';
import 'package:uko_mobile/services/party.dart';

void main() {
  test('Api.reactions forms clean paths', () {
    expect(Api.reactions('token'), '${Api.reactionsBase}/reactions/token');
    expect(Api.reactions('/token'), '${Api.reactionsBase}/reactions/token');
  });

  test('PartyPeer holds device, media and uid info', () {
    final phonePeer = PartyPeer(
      sid: 'sid_phone',
      uid: 101,
      name: 'Alice',
      role: 'host',
      device: 'phone',
      media: true,
    );
    expect(phonePeer.isHost, isTrue);
    expect(phonePeer.uid, 101);
    expect(phonePeer.device, 'phone');
    expect(phonePeer.media, isTrue);

    final tvPeer = PartyPeer(
      sid: 'sid_tv',
      uid: 101,
      name: 'Alice',
      role: 'host',
      device: 'tv',
      media: false,
    );
    expect(tvPeer.uid, 101);
    expect(tvPeer.device, 'tv');
    expect(tvPeer.media, isFalse);
  });

  test('room peers can distinguish other users from own devices', () {
    const myUid = 101;
    final otherUser = PartyPeer(
      sid: 'sid_bob',
      uid: 202,
      name: 'Bob',
      role: 'guest',
      device: 'phone',
      media: true,
    );
    final ownTv = PartyPeer(
      sid: 'sid_tv',
      uid: myUid,
      name: 'Alice',
      role: 'host',
      device: 'tv',
      media: false,
    );

    // Other user should be offered and shown in party tiles
    final shouldOfferOther = otherUser.uid != myUid || otherUser.device != 'tv';
    expect(shouldOfferOther, isTrue);

    // Own TV device in the same room should be skipped from video calls
    final shouldOfferOwnTv = ownTv.uid != myUid || ownTv.device != 'tv';
    expect(shouldOfferOwnTv, isFalse);
  });
}
