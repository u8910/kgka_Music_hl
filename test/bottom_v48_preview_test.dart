import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kgka_music_hl/ui/widgets/mini_player.dart';

void main() {
  testWidgets('v48 bottom preview', (tester) async {
    tester.view.physicalSize = const Size(1170, 900);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Stack(children: [
      // fake content rows scrolling under gradient
      ListView(children: [for (var i=0;i<8;i++) ListTile(leading: Container(width:48,height:48,color: Colors.primaries[i%8]), title: Text('Song $i'), subtitle: const Text('Artist'))]),
      Positioned(left:0,right:0,bottom:0,height:46+50+36,child:DecoratedBox(decoration:BoxDecoration(gradient:LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,colors:[Colors.white.withValues(alpha:0),Colors.white.withValues(alpha:.88),Colors.white],stops:const[0,.38,.55])))),
      Positioned(left:0,right:0,bottom:0,child:Column(mainAxisSize:MainAxisSize.min,children:[
        Padding(padding:const EdgeInsets.fromLTRB(10,10,10,0),child:Container(height:46,decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(23),border:Border.all(color:Colors.black12),boxShadow:const[BoxShadow(color:Color(0x14000000),blurRadius:12,offset:Offset(0,-2))]),child:Row(children:[
          const SizedBox(width:50),
          const Expanded(child:Text('山楂树之恋 - 程佳佳',style:TextStyle(fontSize:14))),
          CustomPaint(size:const Size.square(30),painter:const PlayRingPainter(progress:.35,playing:false,color:Colors.black)),
          const SizedBox(width:10),
          CustomPaint(size:const Size.square(24),painter:const QueueIconPainter(color:Colors.black)),
          const SizedBox(width:12),
        ]))),
        // cover inside pill overlay
        const SizedBox(height:50,child:Row(mainAxisAlignment:MainAxisAlignment.spaceAround,children:[Icon(Icons.explore_outlined,size:24),Icon(Icons.search_outlined,size:24,color:Colors.grey),Icon(Icons.library_music_outlined,size:24,color:Colors.grey),Icon(Icons.person_outline_rounded,size:24,color:Colors.grey)])),
      ])),
      Positioned(left:13,bottom:50+3,child:Container(width:40,height:40,padding:const EdgeInsets.all(4),decoration:const BoxDecoration(shape:BoxShape.circle,color:Color(0xFF141416)),child:const ClipOval(child:ColoredBox(color:Colors.teal)))),
    ]))));
    await tester.pump();
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/bottom_v48.png'));
  });
}
